import CoreGraphics
import Foundation

/// How the app words what stands in the bubble beside its icon.
public enum Talk {
    /// The guard's question in one sentence: "Click “Delete” in Notes?", and below it, small, why it asks. Nothing of
    /// what will be done is left out: what does not fit that form stays as it came.
    public static func question(_ question: String, detail: String) -> (words: String, more: String) {
        let lines = detail.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let app = question.wholeMatch(of: /Let the agent do this in (.+)\?/)?.output.1, lines.count == 2,
              let step = lines.first, !step.isEmpty, step.count <= 90, plain(step), !app.contains(/[“”"?]/),
              let why = lines[1].wholeMatch(of: /Why ask: (.+?)(?: \(#[0-9a-f]{6}\))?/)?.output.1
        else { return (question, detail) }
        return ("\(step) in \(app)?", reason(String(why), step: step))
    }

    /// Why it asks, without what the question already says: that the text there reads “Delete” when it is “Delete” that
    /// gets the click. One that reads anything else stays, word for word.
    private static func reason(_ whole: String, step: String) -> String {
        // A semicolon or a code inside the page's quoted reading is part of the reading.
        var parts = [String](), start = whole.startIndex, quoted = false
        for match in whole.matches(of: #/\\.|"|; /#) {
            if match.output == "\"" { quoted.toggle() } else if match.output == "; ", !quoted {
                parts.append(String(whole[start..<match.range.lowerBound]))
                start = match.range.upperBound
            }
        }
        parts.append(String(whole[start...]))
        var seen = Set<String>()
        let unique = parts.map { $0.replacing(/\ \(#[0-9a-f]{6}\)$/, with: "") }.filter { seen.insert($0).inserted }
        var reasons = unique
        if let label = step.wholeMatch(of: /(?:Click|Right-click) “([^“”]+)”/)?.output.1 {
            let known = ["the text and control there read \"\(label)\"", "the text there reads \"\(label)\"",
                         "the control there reads \"\(label)\"", "it picks \"\(label)\" in a menu"]
            reasons.removeAll { known.contains($0) }
        }
        let why = (reasons.isEmpty ? unique : reasons).joined(separator: "; ")
        if why.lowercased() == "the label may send, delete or buy" { return "This may send, delete or buy something." }
        return why.prefix(1).uppercased() + why.dropFirst() + (reasons.count > 1 && !why.hasSuffix(".") ? "." : "")
    }

    /// Whether the words in quotes, which a page may have drawn, hold nothing that could end the quote or the question
    /// early: “Cancel” in Notes? Nothing is sent. “”.
    private static func plain(_ step: String) -> Bool {
        step.count { "“”\"".contains($0) } == (step.contains("“") ? 2 : 0) && !step.contains("?")
    }

    /// What the agent does now, without the tool's own words: `Act: click "New Note"` is "Click “New Note”…".
    public static func step(_ text: String) -> String {
        var step = text.hasPrefix("Act: ") ? String(text.dropFirst(5)) : text
        step = brief(step.replacing(/"([^"]*)"/) { "“\($0.output.1)”" }, lines: 1, characters: 110)
        guard let first = step.first else { return "Working…" }
        return first.uppercased() + step.dropFirst() + (step.hasSuffix("…") ? "" : "…")
    }

    /// The program that plays, without what macOS calls its helper: "Safari Graphics and Media" is Safari.
    static func program(_ name: String) -> String {
        name.replacing(/\ (?:Graphics and Media|Web Content|Networking|Helper(?: \(.+\))?)$/, with: "")
    }

    /// Room for the words, and how far the bubble may reach: as wide as this, the icon stays where it is.
    public static let textWidth: CGFloat = 390
    static let width: CGFloat = 480

    /// Where the icon and the bubble go: under the menu bar, clear of the middle of the screen, where macOS asks its own
    /// questions. The left edge is always the same, so the icon does not jump as the words change.
    public static func place(_ size: CGSize, in area: CGRect) -> CGRect {
        let x = max(area.minX + 8, min(area.midX - width / 2, area.maxX - size.width - 8))
        return CGRect(x: x.rounded(), y: (area.maxY - 6 - size.height).rounded(), width: size.width, height: size.height)
    }

    /// How tall it may be: a little past the middle of the screen at most, the rest stays the user's.
    public static func tallest(in area: CGRect) -> CGFloat { max(160, area.height * 0.6 - 6) }
}
