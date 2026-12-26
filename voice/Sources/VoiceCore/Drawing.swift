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
    /// A label is a step number, or at most this many letters, digits and plain punctuation.
    public static let labelLength = 24
    /// Points: bigger than a control, the outline could frame a window as if it were the app's own.
    public static let largest = CGSize(width: 480, height: 320)
    /// How long a drawing stays.
    public static let seconds = 15
    /// Between a box's target and the middle of its line: some around words, hardly any around a whole row, as the
    /// next row of a menu or list begins right there.
    static func boxRoom(_ height: CGFloat) -> CGFloat { min(5, max(1, (26 - height) / 2)) }
    /// Around the screen's edge, so the whole line shows.
    static let edge: CGFloat = 8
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

    /// A label that cannot pass for a control's own: a step number, or one line of at most `labelLength` letters,
    /// digits, spaces and plain punctuation. Anything else, control and direction characters, symbols or emoji
    /// included, is no label at all. (`wrangle agent` also drops risky words before it gets here.)
    public static func label(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let plain = CharacterSet.letters.union(.decimalDigits).union(CharacterSet(charactersIn: " .,:'’-"))
        guard let first = line.unicodeScalars.first, line.count <= labelLength,
              CharacterSet.letters.union(.decimalDigits).contains(first),
              line.unicodeScalars.allSatisfy({ plain.contains($0) && $0.properties.generalCategory != .format })
        else { return "" }
        return line
    }

    /// A step the agent acts in: the drawing goes first, so it is never up while the agent clicks.
    public static func clears(step: String) -> Bool { step.hasPrefix("Act: ") }

    /// Whether the drawing stays when the agent has finished.
    public static func stays(after phase: Session.Phase, failed: Bool, answer: String) -> Bool {
        if case .stopping = phase { return false }
        return !failed && !answer.isEmpty
    }

    /// Esc stays the user's while nothing runs, even with a drawing up: the drawing goes by itself, or with the
    /// next request.
    public static func holdsEscape(_ session: Session) -> Bool { session.holdsEscape }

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
    /// `taken`: what is drawn already; a label goes clear of it, and of the marks before it. `text`: the lines of
    /// text on the screen; a label never goes over one, so it cannot relabel a control.
    public static func placed(_ marks: [Mark], screens: [CGRect], keepOut: CGRect, taken: [CGRect] = [],
                              text: [CGRect] = []) -> [Placed] {
        var taken = taken + text + marks.map(\.target)
        let wordsOut = keepOut.insetBy(dx: -labelMargin, dy: -labelMargin)
        let keepOut = keepOut.insetBy(dx: -margin, dy: -margin)
        return marks.prefix(most).compactMap { mark in
            guard let screen = screens.first(where: { $0.contains(CGPoint(x: mark.target.midX, y: mark.target.midY)) })
            else { return nil }
            // One that leaves the screen a little is about the part of it that shows.
            let target = mark.target.intersection(screen)
            let fits = { (rect: CGRect) in screen.contains(rect) && !rect.intersects(keepOut) }
            let fitsWords = { (rect: CGRect) in
                screen.contains(rect) && !rect.intersects(wordsOut) && !taken.contains { $0.intersects(rect) }
            }
            var outline: CGRect
            switch mark.shape {
            case .circle:
                // An ellipse through the corners of the target, plus a little room.
                let pad = max(10, target.height * 0.35)
                outline = target.insetBy(dx: -pad - target.width * 0.12, dy: -pad)
            case .box:
                let room = boxRoom(target.height)
                outline = target.insetBy(dx: -room, dy: -room)
            case .arrow, .label: outline = target
            }
            // At the edge of the screen (a profile picture, a corner button) the outline gives way, not the mark.
            if mark.shape == .circle || mark.shape == .box {
                outline = outline.intersection(screen.insetBy(dx: edge, dy: edge))
                // Nothing, or a sliver, is left of one that is all but off the screen.
                guard outline.width >= 12, outline.height >= 12 else { return nil }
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
                // Beside the target: below, above, right, left; a label alone sits right of its target first.
                let below = CGRect(x: anchor.x - size.width / 2, y: anchor.y < outline.minY ? anchor.y - size.height - 4 : anchor.y + 4,
                                   width: size.width, height: size.height)
                let above = CGRect(x: outline.midX - size.width / 2, y: outline.minY - size.height - 4, width: size.width, height: size.height)
                let right = CGRect(x: outline.maxX + 6, y: outline.midY - size.height / 2, width: size.width, height: size.height)
                let left = CGRect(x: outline.minX - size.width - 6, y: outline.midY - size.height / 2, width: size.width, height: size.height)
                let further = CGRect(x: outline.minX, y: outline.maxY + 4 + size.height, width: size.width, height: size.height)
                let options = mark.shape == .label ? [right, left, below, above] : [below, above, right, left, further]
                // With no room clear of the panel the mark goes without its words.
                labelFrame = options.first(where: fitsWords)
            }
            if mark.shape == .label && labelFrame == nil { return nil }
            taken += [outline] + [labelFrame].compactMap { $0 }
            return Placed(shape: mark.shape, outline: outline, tail: tail, label: labelFrame == nil ? "" : mark.label,
                          labelFrame: labelFrame)
        }
    }

    /// A box as drawn: one even line with straight sides and round corners, clockwise from the top left. `rect` has
    /// its origin at the bottom left, as a layer does.
    public static func box(_ rect: CGRect) -> CGPath {
        // On whole points, so that all four sides are equally sharp.
        let rect = CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(), width: rect.width.rounded(), height: rect.height.rounded())
        let radius = min(8, rect.width / 2, rect.height / 2)
        let corners = [CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.minY),
                       CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.minX, y: rect.maxY)]
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        for (corner, next) in zip(corners, corners.dropFirst() + corners.prefix(1)) {
            path.addArc(tangent1End: corner, tangent2End: next, radius: radius)
        }
        path.closeSubpath()
        return path
    }

    /// The user clicked at `point`: which marks go. What a mark is on may close or change with it (a menu does), so
    /// a single one goes with any click. Of several steps only the one clicked goes; the others are still to do.
    public static func gone(_ marks: [Placed], clicked point: CGPoint) -> [Bool] {
        marks.count == 1 ? [true] : marks.map { $0.outline.contains(point) }
    }

    /// Whether a placed mark stays clear of the panel at `frame`, as `placed` requires: for when the panel grows.
    public static func clear(_ mark: Placed, of frame: CGRect) -> Bool {
        var lines = mark.outline
        if let tail = mark.tail { lines = lines.union(CGRect(origin: tail, size: .zero)) }
        return !lines.intersects(frame.insetBy(dx: -margin, dy: -margin))
            && !(mark.labelFrame?.intersects(frame.insetBy(dx: -labelMargin, dy: -labelMargin)) ?? false)
    }
}
