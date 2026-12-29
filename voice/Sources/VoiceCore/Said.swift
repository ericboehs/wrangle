import CoreGraphics
import Foundation

/// What the bubble holds once a request has ended: an agent's answer, or what came of it. The app writes the title. It
/// never stands with a question, nor looks like one: only those have keys.
public struct Said: Equatable, Sendable {
    public let title, text: String
    public let markdown: Markdown?
    /// Whose words these are: an agent's get the agent's own look.
    public let agent, failed: Bool

    /// The title of an agent without a name of its own.
    public static let usual = "Agent says"
    /// Room for a long answer; the bubble itself cuts at the last line that fits the screen.
    public static let lines = 40
    public static let characters = 3000

    /// Words of an agent, under a title that says so. `heading`: the app's line about a named agent ("Builder says").
    public init?(agent text: String, heading: String = "", failed: Bool = false, quoted: Bool = false, note: String = "") {
        let source = Said.clean(text)
        var answer = failed ? Markdown(literal: source) : Markdown(String(source.prefix(20_000)), quoted: quoted)
        // A replay hint can contain a literal label. Keep it out of the parser, even after a broken fence.
        answer.appendNote(Agents.visible(note))
        guard !answer.text.isEmpty else { return nil }
        answer.limit()
        markdown = answer
        (self.text, self.failed, agent) = (answer.text, failed, true)
        let named = Agents.visible(heading).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        title = !named.isEmpty ? brief(named, characters: 60) : failed ? "Agent did not finish" : Said.usual
    }

    /// What came of a request, in the app's words: the first line is the title.
    public init?(result: String, failed: Bool = false) {
        markdown = nil
        let all = brief(Said.clean(result), lines: Said.lines, characters: Said.characters)
        let parts = all.split(separator: "\n", maxSplits: 1).map(String.init)
        guard var first = parts.first else { return nil }
        if first.hasPrefix("✓ ") { first.removeFirst(2) }
        // A long first line, such as a tool's error, reads better as text.
        let long = first.count > 80
        title = long ? (failed ? "Not done" : "Done") : first
        text = long ? all : parts.count > 1 ? parts[1] : ""
        (agent, self.failed) = (false, failed)
    }

    /// Nothing hidden in it, no run of empty lines.
    private static func clean(_ text: String) -> String {
        Agents.visible(text).replacing(/\n[ ]*(?:\n[ ]*)+/, with: "\n\n")
    }

    /// Outside a session nothing replaces it: time to read it, 6 to 45 seconds.
    public var seconds: Int { min(45, max(6, 3 + (title + " " + text).split(whereSeparator: \.isWhitespace).count / 3)) }

    /// Esc puts the card away, but is taken from other apps only while the card is up and still being read.
    public static func holdsEscape(up: Bool, until: ContinuousClock.Instant, now: ContinuousClock.Instant = .now) -> Bool {
        up && now < until
    }
}
