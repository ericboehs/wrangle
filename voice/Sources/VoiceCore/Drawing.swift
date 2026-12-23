import CoreGraphics
import Foundation

/// One mark the agent draws to show the user something: a circle, box, arrow or short label around a place on the
/// screen, in screen points with the origin at the top left of the main display, as `wrangle agent` sends it.
public struct Mark: Equatable, Sendable {
    public enum Shape: String, Sendable { case circle, box, arrow, label }
    public let shape: Shape
    public let target: CGRect
    public let label: String

    public init(shape: Shape, target: CGRect, label: String = "") {
        self.shape = shape
        self.target = target
        self.label = Drawing.label(label)
    }
}

/// What may reach the screen, and where. The agent reads hostile pages, so a drawing must never pass for this app's
/// panel or its questions: few marks, outlines only, short labels of plain visible text, and nothing near the panel.
public enum Drawing {
    public static let most = 5
    public static let labelLength = 32
    /// Points: bigger than a control, the outline could frame a window as if it were the app's own.
    public static let largest = CGSize(width: 480, height: 320)
    /// How long a drawing stays.
    public static let seconds = 15
    /// Around the panel, where no line of a drawing goes.
    public static let margin: CGFloat = 8
    /// Around the panel, where no label goes: words beside it could read as the panel's own.
    public static let labelMargin: CGFloat = 60

    /// The marks of a `draw` line; anything not well formed is left out.
    public static func marks(_ list: [[String: Any]]) -> [Mark] {
        list.prefix(most).compactMap { item in
            guard let shape = (item["shape"] as? String).flatMap(Mark.Shape.init(rawValue:)) else { return nil }
            let numbers = ["x", "y", "w", "h"].compactMap { (item[$0] as? NSNumber)?.doubleValue }
            guard numbers.count == 4, numbers.allSatisfy(\.isFinite), (1...largest.width).contains(numbers[2]),
                  (1...largest.height).contains(numbers[3]) else { return nil }
            return Mark(shape: shape, target: CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]),
                        label: item["label"] as? String ?? "")
        }
    }

    /// One line of plain text: control, format (bidi) and unassigned characters go, at most `labelLength` long.
    public static func label(_ text: String) -> String {
        let kept = text.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate:
                return scalar == "\n" || scalar == "\t"
            default: return true
            }
        }
        let line = String(String.UnicodeScalarView(kept)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > labelLength ? String(line.prefix(labelLength - 1)) + "…" : line
    }

    /// A mark as drawn: the outline around its target, where an arrow starts, and where its label goes.
    public struct Placed: Equatable, Sendable {
        public let shape: Mark.Shape
        public let outline: CGRect
        public let tail: CGPoint?
        public let label: String
        public let labelFrame: CGRect?
    }

    /// Room for a label: a guess from its length, generous so the drawn text fits.
    public static func labelSize(_ text: String) -> CGSize {
        CGSize(width: CGFloat(text.count) * 12 + 16, height: 30)
    }

    /// Each mark placed on the screen that holds it, clear of `keepOut` (the panel and its margin). A mark that
    /// would touch it, or leave its screen, is dropped whole: never moved over the panel, never half drawn.
    /// `taken`: what is drawn already; a label goes clear of it, and of the marks before it.
    public static func placed(_ marks: [Mark], screens: [CGRect], keepOut: CGRect, taken: [CGRect] = []) -> [Placed] {
        var taken = taken + marks.map(\.target)
        let wordsOut = keepOut.insetBy(dx: -labelMargin, dy: -labelMargin)
        let keepOut = keepOut.insetBy(dx: -margin, dy: -margin)
        return marks.prefix(most).compactMap { mark in
            guard let screen = screens.first(where: { $0.contains(CGPoint(x: mark.target.midX, y: mark.target.midY)) })
            else { return nil }
            let fits = { (rect: CGRect) in screen.contains(rect) && !rect.intersects(keepOut) }
            let fitsWords = { (rect: CGRect) in
                screen.contains(rect) && !rect.intersects(wordsOut) && !taken.contains { $0.intersects(rect) }
            }
            let outline: CGRect
            switch mark.shape {
            case .circle:
                // An ellipse through the corners of the target, plus a little room.
                let pad = max(10, mark.target.height * 0.35)
                outline = mark.target.insetBy(dx: -pad - mark.target.width * 0.12, dy: -pad)
            case .box: outline = mark.target.insetBy(dx: -6, dy: -6)
            case .arrow, .label: outline = mark.target
            }
            guard fits(outline) else { return nil }
            var tail: CGPoint?
            if mark.shape == .arrow {
                // From below right first, then the other corners: whichever keeps the whole arrow clear.
                let tip = CGPoint(x: outline.midX, y: outline.midY)
                let reach: CGFloat = 90
                tail = [(1, 1), (-1, 1), (1, -1), (-1, -1)].map { dx, dy in
                    CGPoint(x: tip.x + reach * dx + outline.width / 2 * dx, y: tip.y + reach * dy * 0.8 + outline.height / 2 * dy)
                }.first { point in fits(CGRect(x: min(point.x, tip.x), y: min(point.y, tip.y),
                                               width: abs(point.x - tip.x), height: abs(point.y - tip.y)).insetBy(dx: -8, dy: -8)) }
                guard tail != nil else { return nil }
            }
            var labelFrame: CGRect?
            if !mark.label.isEmpty {
                let size = labelSize(mark.label)
                let anchor = tail ?? CGPoint(x: outline.midX, y: outline.maxY)
                let options = mark.shape == .label
                    ? [CGRect(x: outline.midX - size.width / 2, y: outline.midY - size.height / 2, width: size.width, height: size.height)]
                    : [CGRect(x: anchor.x - size.width / 2, y: anchor.y < outline.minY ? anchor.y - size.height - 4 : anchor.y + 4,
                              width: size.width, height: size.height),
                       CGRect(x: outline.midX - size.width / 2, y: outline.minY - size.height - 4, width: size.width, height: size.height),
                       CGRect(x: outline.maxX + 6, y: outline.midY - size.height / 2, width: size.width, height: size.height),
                       CGRect(x: outline.minX - size.width - 6, y: outline.midY - size.height / 2, width: size.width, height: size.height),
                       CGRect(x: outline.minX, y: outline.maxY + 4 + size.height, width: size.width, height: size.height)]
                // With no room clear of the panel the mark goes without its words.
                labelFrame = options.first(where: fitsWords)
            }
            if mark.shape == .label && labelFrame == nil { return nil }
            taken += [outline] + [labelFrame].compactMap { $0 }
            return Placed(shape: mark.shape, outline: outline, tail: tail, label: labelFrame == nil ? "" : mark.label,
                          labelFrame: labelFrame)
        }
    }

    /// Whether a placed mark stays clear of the panel at `frame`, as `placed` requires: for when the panel grows.
    public static func clear(_ mark: Placed, of frame: CGRect) -> Bool {
        var lines = mark.outline
        if let tail = mark.tail { lines = lines.union(CGRect(origin: tail, size: .zero)) }
        return !lines.intersects(frame.insetBy(dx: -margin, dy: -margin))
            && !(mark.labelFrame?.intersects(frame.insetBy(dx: -labelMargin, dy: -labelMargin)) ?? false)
    }
}
