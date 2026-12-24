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
    /// The screen's text at the very point.
    public var lines: [String]

    public init(frame: CGRect?, said: [String], row: [String], lines: [String]) {
        self.frame = frame
        self.said = said
        self.row = row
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

    /// With nothing to go by from accessibility the screen's text must be the same.
    public func same(as other: ClickPlace) -> Bool {
        guard frame == other.frame, said == other.said, row == other.row else { return false }
        return !(frame == nil || said.isEmpty) || lines == other.lines
    }

    /// Asked with whatever else is asked about a click on one of several places alike. A yes holds for this very
    /// place in this very row: were a row to come or go meanwhile, it is asked again.
    public func reason(at point: CGPoint) -> String {
        let box = frame ?? CGRect(origin: point, size: .zero)
        let numbers = [box.minX, box.minY, box.width, box.height].map { String(Int($0.rounded())) }
        let beside = row.first.map { ", beside \"\(FocusGuard.quote($0))\"" } ?? ""
        return "several places say it; this is the one at \(Int(point.x.rounded())),\(Int(point.y.rounded())) on the screen"
            + "\(beside) (#\(FocusGuard.tag(numbers + said + row)))"
    }
}
