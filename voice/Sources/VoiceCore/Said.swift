import CoreGraphics
import Foundation

/// What the bubble below the HUD holds: an agent's answer, or what came of a request. The app writes the title,
/// so an agent's words always stand under the agent's name; they never reach the HUD, where the questions are.
public struct Said: Equatable, Sendable {
    public let title, text: String
    /// Whose words these are: an agent's get the agent's own look.
    public let agent, failed: Bool

    /// Room for a long answer; the bubble itself cuts at the last line that fits the screen.
    public static let lines = 40
    public static let characters = 3000

    /// Words of an agent, under a title that says so. `heading`: the app's line about a named agent ("Builder says").
    public init?(agent text: String, heading: String = "", failed: Bool = false) {
        let text = Said.tidy(text)
        guard !text.isEmpty else { return nil }
        (self.text, self.failed, agent) = (text, failed, true)
        let named = Agents.visible(heading).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        title = !named.isEmpty ? brief(named, characters: 60) : failed ? "Agent did not finish" : "Agent says"
    }

    /// What came of a request, in the app's words: the first line is the title.
    public init?(result: String, failed: Bool = false) {
        let all = Said.tidy(result)
        let parts = all.split(separator: "\n", maxSplits: 1).map(String.init)
        guard var first = parts.first else { return nil }
        if first.hasPrefix("✓ ") { first.removeFirst(2) }
        // A long first line, such as a tool's error, reads better as text.
        let long = first.count > 80
        title = long ? (failed ? "Not done" : "Done") : first
        text = long ? all : parts.count > 1 ? parts[1] : ""
        (agent, self.failed) = (false, failed)
    }

    /// Nothing hidden in it, no run of empty lines, and not endless.
    private static func tidy(_ text: String) -> String {
        let shown = Agents.visible(text).replacing(/\n[ ]*(?:\n[ ]*)+/, with: "\n\n")
        return brief(shown.trimmingCharacters(in: .whitespacesAndNewlines), lines: lines, characters: characters)
    }

    /// Outside a session nothing replaces it: time to read it, 6 to 45 seconds.
    public var seconds: Int { min(45, max(6, 3 + (title + " " + text).split(whereSeparator: \.isWhitespace).count / 3)) }

    /// Esc puts the card away, but is taken from other apps only while the card is up and still being read.
    public static func holdsEscape(up: Bool, until: ContinuousClock.Instant, now: ContinuousClock.Instant = .now) -> Bool {
        up && now < until
    }

    /// Just below the HUD (screen points, y up), centred under it and kept on the screen.
    public static func place(_ size: CGSize, below hud: CGRect, in area: CGRect) -> CGRect {
        let x = min(max(hud.midX - size.width / 2, area.minX + 8), max(area.minX + 8, area.maxX - size.width - 8))
        return CGRect(x: x.rounded(), y: (hud.minY - 8 - size.height).rounded(), width: size.width, height: size.height)
    }

    /// How tall it may be: a little past the middle of the screen at most, the rest stays the user's.
    public static func tallest(below hud: CGRect, in area: CGRect) -> CGFloat {
        max(120, hud.minY - 8 - (area.minY + area.height * 0.4))
    }
}
