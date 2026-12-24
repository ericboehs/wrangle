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
    /// be the same. Only letters beside it count: a player's time runs on.
    public func same(as other: ClickPlace, element: Bool) -> Bool {
        guard frame == other.frame, said == other.said, Self.steady(row) == Self.steady(other.row) else { return false }
        if frame == nil || said.isEmpty { return lines == other.lines && Self.steady(beside) == Self.steady(other.beside) }
        return element || !Self.steady(row).isEmpty || Self.steady(beside) == Self.steady(other.beside)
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
        return steady(beside(target, lines: was)) == steady(beside(target, lines: now))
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
