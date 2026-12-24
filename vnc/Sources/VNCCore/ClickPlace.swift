import CoreGraphics
import Foundation

/// What is under a click: enough to tell that it is still the same thing a moment later, or after a question. Two
/// rows with the same button differ in what the rows say.
public struct ClickPlace: Equatable, Sendable {
    /// By accessibility; nil when nothing there answers.
    public var frame: CGRect?
    /// What the control says of itself.
    public var said: [String]
    /// What the row around it says.
    public var row: [String]
    /// What the screen says level with it.
    public var beside: [String]
    /// The screen's text at the very point.
    public var lines: [String]

    public init(frame: CGRect?, said: [String], row: [String], beside: [String] = [], lines: [String]) {
        self.frame = frame
        self.said = said
        self.row = row
        self.beside = beside
        self.lines = lines
    }

    /// Too much is in these to be one row.
    public static let wide: Set<String> = ["AXWindow", "AXApplication", "AXWebArea", "AXScrollArea", "AXSheet", "AXTable",
                                           "AXOutline", "AXList", "AXBrowser", "AXSplitGroup", "AXTabGroup"]

    /// The lines level with a point, other than the one it is on, left to right.
    public static func beside(_ target: VNCBatchPoint, lines: [OCRLine]) -> [String] {
        lines.filter { line in
            let level = (line.y - line.h / 2...line.y + line.h + line.h / 2).contains(target.y)
            return level && !(line.x - 4...line.x + line.w + 4).contains(target.x)
        }.sorted { $0.x < $1.x }.map(\.text)
    }

    /// `element`: accessibility gives the very same thing there. With nothing to go by from it the screen's text must
    /// be the same. A player's time runs on, so only letters count, and for another thing its numbers too: Invoice 101
    /// is not Invoice 102.
    public func same(as other: ClickPlace, element: Bool) -> Bool {
        guard frame == other.frame, said == other.said, Self.steady(row) == Self.steady(other.row) else { return false }
        guard element || (Self.numbers(row) == Self.numbers(other.row) && Self.numbers(beside) == Self.numbers(other.beside))
        else { return false }
        if frame == nil || said.isEmpty { return lines == other.lines && Self.steady(beside) == Self.steady(other.beside) }
        return element || !Self.steady(row).isEmpty || Self.steady(beside) == Self.steady(other.beside)
    }

    /// Whether this, read with the mouse over it, is still what was found before the mouse came. A hover may show or
    /// hide a time, or lift a card by a few points, but only when accessibility gives the very same thing, it says the
    /// same, and so do the letters of its row: anything else may be another row.
    public func hovered(from first: ClickPlace, element: Bool) -> Bool {
        if same(as: first, element: element) { return true }
        guard element, said == first.said, Self.near(frame, first.frame), Self.kept(row, first.row) else { return false }
        if frame == nil || said.isEmpty { return lines == first.lines && Self.kept(beside, first.beside) }
        // With no row to tell it by, a list that moved may have put its next row there.
        return frame == first.frame || !Self.split(row).rest.isEmpty || Self.kept(beside, first.beside)
    }

    /// Whether accessibility alone, read just now, can tell this from the next row. `beside` comes from the last
    /// picture, so right before the button goes down it proves nothing. Where accessibility gives nothing at all there
    /// is only that picture.
    public func provable(element: Bool) -> Bool {
        element || frame == nil || !Self.steady(row).isEmpty
    }

    /// How far a hover may move an edge: much less than any row is high.
    static let lift: CGFloat = 4

    private static func near(_ one: CGRect?, _ other: CGRect?) -> Bool {
        guard let one, let other else { return one == nil && other == nil }
        return [one.minX - other.minX, one.minY - other.minY, one.maxX - other.maxX, one.maxY - other.maxY]
            .allSatisfy { abs($0) <= lift }
    }

    /// The same letters, but for a time that only one of them has. 9:00 AM is not 9:00 PM.
    private static func kept(_ texts: [String], _ first: [String]) -> Bool {
        let now = split(texts), was = split(first)
        return now.rest == was.rest && (now.times == was.times || now.times.isEmpty || was.times.isEmpty)
    }

    /// The letters of texts without their times of day, and those of the times.
    private static func split(_ texts: [String]) -> (rest: [String], times: [String]) {
        (steady(texts.map(withoutTimes)),
         steady(texts.flatMap { text in text.matches(of: time).map { String($0.output).lowercased() } }))
    }

    /// The numbers in texts, other than times.
    private static func numbers(_ texts: [String]) -> [String] {
        texts.flatMap { withoutTimes($0).split { !$0.isNumber }.map(String.init) }
    }

    private static func withoutTimes(_ text: String) -> String { text.replacing(time, with: " ") }

    private static var time: Regex<Substring> {
        /(?i)\b\d{1,2}(?:(?::\d{2}){1,2}(?:\s*[ap]\.?m\b)?|\s*[ap]\.?m\b)/
    }

    /// Whether a new picture still has the words at the point they were found at. The page may have moved while the
    /// first picture was read, before anything there could be compared. Where several places say them, the text
    /// level with this one must be the same too.
    public static func stillSays(_ query: String, numbered: Bool, at target: VNCBatchPoint, was: [OCRLine], now: [OCRLine])
        -> Bool
    {
        let old = VNCSays.places(query: query, in: was)
        let new = VNCSays.places(query: query, in: now)
        func here(_ places: [VNCSaysMatch]) -> VNCSaysMatch? {
            places.first { ($0.x...$0.x + $0.w).contains(target.x) && ($0.y...$0.y + $0.h).contains(target.y) }
        }
        guard let first = here(old), let second = here(new), second.exact || !first.exact else { return false }
        guard numbered || old.count > 1 || new.count > 1 else { return true }
        let level = (now: beside(target, lines: now), was: beside(target, lines: was))
        return kept(level.now, level.was) && numbers(level.now) == numbers(level.was)
    }

    private static func steady(_ texts: [String]) -> [String] {
        FocusGuard.nonBlank(texts.map { $0.filter(\.isLetter) })
    }

    /// Asked with whatever else is asked about a click on one of several places alike. A yes holds for this very
    /// place in this very row: were a row to come or go meanwhile, it is asked again.
    public func reason(at point: CGPoint) -> String {
        let box = frame ?? CGRect(origin: point, size: .zero)
        let numbers = [box.minX, box.minY, box.width, box.height].map { String(Int($0.rounded())) }
        let near = (row + beside).first.map { ", beside \"\(FocusGuard.quote($0))\"" } ?? ""
        return "several places say it; this is the one at \(Int(point.x.rounded())),\(Int(point.y.rounded())) on the screen"
            + "\(near) (#\(FocusGuard.tag(numbers + said + row + beside)))"
    }
}
