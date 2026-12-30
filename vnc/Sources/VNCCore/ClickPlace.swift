import CoreGraphics
import Foundation

/// What is under a click: enough to tell that it is still the same thing a moment later, or after a question. Two
/// rows with the same button differ in what the rows say.
public struct ClickPlace: Equatable, Sendable {
    /// By accessibility; nil when nothing there answers.
    public var frame: CGRect?
    public var role: String?
    /// What the control says of itself.
    public var said: [String]
    /// What the row around it says.
    public var row: [String]
    /// What the screen says level with it.
    public var beside: [String]
    /// The screen's text at the very point.
    public var lines: [String]

    public init(frame: CGRect?, said: [String], row: [String], beside: [String] = [], lines: [String], role: String? = nil) {
        self.frame = frame
        self.role = role
        self.said = said
        self.row = row
        self.beside = beside
        self.lines = lines
    }

    /// A window not in the app's picture can arrive during the last look, even over an allowed dialog.
    public static func confirmed(owner: pid_t?, sure: () async throws -> Bool,
                                 ownerNow: () async throws -> pid_t?, changed: Error,
                                 isolation: isolated (any Actor)? = #isolation) async throws -> Bool {
        guard try await sure() else { return false }
        guard try await ownerNow() == owner else { throw changed }
        return true
    }

    /// Too much is in these to be one row.
    public static let wide: Set<String> = ["AXWindow", "AXApplication", "AXWebArea", "AXScrollArea", "AXSheet", "AXTable",
                                           "AXOutline", "AXList", "AXBrowser", "AXSplitGroup", "AXTabGroup"]

    /// Pixels can show a link through a transparent cover. The page or a nameless container answering for
    /// the hit is not the link. This is a veto only: an agreeing name never replaces reading the pixels.
    /// `enclosing`: each whole label of the link, button or heading around a fragment of text.
    public func reachesWebText(_ query: String, placeholder: String? = nil, enclosing: () -> [String] = { [] }) -> Bool {
        guard let role, !Self.wide.contains(role), let frame, !frame.isEmpty else { return false }
        func fold(_ text: String) -> String {
            String(text.map { c in "‘’ʼ".contains(c) ? "'" : "‐‑–−".contains(c) ? "-" : c })
        }
        let wanted = fold(query)
        let own = FocusGuard.nonBlank(said).map(fold)
        if NamedTree.match(wanted, anyOf: own) != nil { return true }
        if FocusGuard.textRoles.contains(role), let placeholder {
            return NamedTree.match(wanted, fold(placeholder)) != nil
        }
        // Only an inline fragment may borrow the rest of its label, never an unrelated control.
        guard role == "AXStaticText", own.contains(where: { NamedTree.match($0, wanted) != nil }) else { return false }
        return NamedTree.match(wanted, anyOf: enclosing().map(fold)) != nil
    }

    /// The lines level with a point, other than the one it is on, left to right.
    public static func beside(_ target: VNCBatchPoint, lines: [OCRLine]) -> [String] {
        level(target, lines: lines).filter { !on(target, $0) }.map(\.text)
    }

    private static func on(_ target: VNCBatchPoint, _ line: OCRLine) -> Bool {
        (line.x - 4...line.x + line.w + 4).contains(target.x)
    }

    /// The lines level with a point in reading order: two one above the other start at the same x, give or take a pixel.
    private static func level(_ target: VNCBatchPoint, lines: [OCRLine]) -> [OCRLine] {
        var rows: [[OCRLine]] = []
        let level = lines.filter { ($0.y - $0.h / 2...$0.y + $0.h + $0.h / 2).contains(target.y) }
        for line in level.sorted(by: { $0.y * 2 + $0.h < $1.y * 2 + $1.h }) {
            if let first = rows.last?.first, line.y * 2 + line.h - first.y * 2 - first.h <= min(first.h, line.h) {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        return rows.flatMap { $0.sorted { $0.x < $1.x } }
    }

    /// The part of the picture level with a point, as wide as the picture, with its lines whole. `step`: pixels per
    /// point, as only whole points can be captured.
    public static func strip(_ target: VNCBatchPoint, lines: [OCRLine], width: Int, height: Int, step: Int)
        -> Framebuffer.Rect?
    {
        let level = level(target, lines: lines)
        let margin = max(20 * step, (level.map(\.h).max() ?? 0) / 2)
        let top = max(0, (level.map(\.y) + [target.y]).min()! - margin) / step * step
        let bottom = (level.map { $0.y + $0.h } + [target.y]).max()! + margin
        return Framebuffer.Rect(x: 0, y: top, width: width, height: (bottom - top + step - 1) / step * step)
            .clipped(width: width, height: height)
    }

    /// `element`: accessibility gives the very same thing there. With nothing to go by from it the screen's text must
    /// be the same. A player's time runs on, so only letters count, and for another thing its numbers too: Invoice 101
    /// is not Invoice 102. `alike`: several places say the words, so everything in the row counts for the very same
    /// thing too, as a list may use it again for another row.
    public func same(as other: ClickPlace, element: Bool, alike: Bool = false) -> Bool {
        guard role == other.role, frame == other.frame, said == other.said, Self.steady(row) == Self.steady(other.row) else { return false }
        if alike {
            guard Self.whole(row, other.row, hover: element), Self.whole(beside, other.beside, hover: element) else { return false }
        }
        guard element || (Self.numbers(row) == Self.numbers(other.row) && Self.numbers(beside) == Self.numbers(other.beside))
        else { return false }
        if frame == nil || said.isEmpty { return lines == other.lines && Self.steady(beside) == Self.steady(other.beside) }
        return element || !Self.steady(row).isEmpty || Self.steady(beside) == Self.steady(other.beside)
    }

    /// An independently identified list label can outlive a status update next to it. Only
    /// the very same accessibility object, with its entire harmless name and bounds, qualifies.
    public func unchangedLabel(_ query: String, from first: ClickPlace, element: Bool, refused: NSRegularExpression?) -> Bool {
        guard element, let frame, !frame.isEmpty, frame == first.frame, role == first.role,
              ["AXStaticText", "AXButton"].contains(role), said == first.said,
              NamedTree.match(query, anyOf: said) == .exact else { return false }
        return LookOnce.harmless(said + [query], address: nil, refused: refused,
                                 surrounding: first.row + row + first.lines + lines)
    }

    /// Whether this, read with the mouse over it, is still what was found before the mouse came. A hover may show or
    /// hide a time, or lift a card by a few points, but only when accessibility gives the very same thing, it says the
    /// same, and so do the letters of its row: anything else may be another row.
    public func hovered(from first: ClickPlace, element: Bool, alike: Bool = false, at point: CGPoint? = nil) -> Bool {
        if same(as: first, element: element, alike: alike) { return true }
        guard element, role == first.role, said == first.said, Self.kept(row, first.row) else { return false }
        if !Self.near(frame, first.frame) {
            guard let point, let frame, let old = first.frame, role?.isEmpty == false, !FocusGuard.nonBlank(said).isEmpty,
                Self.resized(frame, old, at: point) else { return false }
            return lines == first.lines && row == first.row && beside == first.beside
        }
        if alike {
            guard Self.whole(row, first.row, hover: true), Self.whole(beside, first.beside, hover: true) else { return false }
        }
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

    /// Bold type can add roughly a character to a label. Bound it by one 16-point em and 15% of the
    /// narrower width. One box must contain the other horizontally; neither vertical edge may move.
    public static func resized(_ one: CGRect, _ other: CGRect, at point: CGPoint) -> Bool {
        let change = abs(one.width - other.width)
        return change > 0 && change <= min(16, min(one.width, other.width) * 0.15)
            && one.minY == other.minY && one.maxY == other.maxY
            && (one.contains(other) || other.contains(one)) && one.contains(point) && other.contains(point)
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

    /// The same text but for spaces and the marks a picture is read with or without, with the same numbers and times.
    /// `hover`: a time may be there on one side only. `timed` false: a time may run on.
    private static func whole(_ texts: [String], _ first: [String], hover: Bool, timed: Bool = true) -> Bool {
        func rest(_ texts: [String]) -> String {
            texts.map(withoutTimes).joined().lowercased().filter { !$0.isWhitespace && !loose.contains($0) }
        }
        func times(_ texts: [String]) -> [String] {
            texts.flatMap { $0.matches(of: time).map { String($0.output).lowercased() } }
                .map { $0.filter { $0.isLetter || (timed && $0.isNumber) } }.filter { !$0.isEmpty }
        }
        let (now, was) = (times(texts), times(first))
        return rest(texts) == rest(first) && numbers(texts) == numbers(first)
            && (now == was || (hover && (now.isEmpty || was.isEmpty)))
    }

    private static let loose = Set(".,:;'\"`´‘’“”…·•|-–—")

    /// Whether more than one place in either picture says the words.
    public static func several(_ query: String, _ was: [OCRLine], _ now: [OCRLine] = []) -> Bool {
        VNCSays.places(query: query, in: was).count > 1 || VNCSays.places(query: query, in: now).count > 1
    }

    /// Whether a new picture still has the words at the point they were found at. The page may have moved while the
    /// first picture was read, before anything there could be compared. Where several places say them, the text
    /// level with this one must be the same too; where only one does, it must not have come to another row.
    public static func stillSays(_ query: String, numbered: Bool, at target: VNCBatchPoint, was: [OCRLine], now: [OCRLine])
        -> Bool
    {
        guard let first = here(query, target, was), let second = here(query, target, now),
            second.exact || !first.exact || onlyTimes(besides: query, in: second.text)
        else { return false }
        let several = several(query, was, now)
        let level = (now: level(target, lines: now).map(\.text), was: level(target, lines: was).map(\.text))
        if numbered || several { return whole(level.now, level.was, hover: true, timed: several) }
        return !moved(query, target, was: was, now: now)
    }

    /// The same for two pictures of only the strip level with the point. A title wrapped over lines is not whole in it,
    /// and what was found by its name has no words: then the line at the point must say the same, if there is one.
    public static func stillLevel(_ query: String?, alike: Bool, at target: VNCBatchPoint, was: [OCRLine], now: [OCRLine],
                                  uniqueHit: Bool = false)
        -> Bool
    {
        if let query, here(query, target, was) != nil {
            guard stillSays(query, numbered: false, at: target, was: was, now: now) else { return false }
        } else {
            let (line, first) = (pointed(target, now), pointed(target, was))
            guard line == first || (!line.isEmpty && !first.isEmpty && (line.contains(first) || first.contains(line)))
            else { return false }
        }
        guard alike else { return !moved(query ?? "", target, was: was, now: now) }
        // Only the full reading can tell that a second row isn't identical
        // except for its time. Don't infer uniqueness from a cropped strip.
        let clock = uniqueHit && query.map { !several($0, was, now) && withoutTimes($0) == $0 } == true
        return whole(level(target, lines: now).map(\.text), level(target, lines: was).map(\.text), hover: true, timed: !clock)
    }

    /// Whether an address says where a link goes: "#", javascript: and the page's own address are shared by links
    /// that do different things.
    public static func leads(_ url: URL, from page: URL?) -> Bool {
        func bare(_ url: URL) -> String { url.absoluteString.split(separator: "#", omittingEmptySubsequences: false)[0].description }
        guard let page, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
        return bare(url) != bare(page)
    }

    /// Positive evidence from the whole picture, not merely the absence of a second match.
    public static func unique(_ query: String, at target: VNCBatchPoint, in lines: [OCRLine]) -> CGRect? {
        let places = VNCSays.places(query: query, in: lines)
        guard places.count == 1, let one = places.first else { return nil }
        let box = CGRect(x: one.x, y: one.y, width: one.w, height: one.h)
        return box.contains(CGPoint(x: target.x, y: target.y)) ? box : nil
    }

    /// Ignore only whole lines inside a playing preview. A line that crosses its edge stays
    /// in the ordinary comparison, and the title must stand on its own in both pictures.
    public static func sameCaption(_ query: String, at target: VNCBatchPoint, outside video: CGRect,
                                   was: [OCRLine], now: [OCRLine]) -> Bool {
        func outside(_ lines: [OCRLine]) -> [OCRLine] {
            lines.filter { !video.contains(CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.h)) }
        }
        guard let first = unique(query, at: target, in: was), let last = unique(query, at: target, in: now),
            !video.intersects(first), !video.intersects(last) else { return false }
        let old = outside(was), fresh = outside(now)
        return unique(query, at: target, in: old) == first && unique(query, at: target, in: fresh) == last
            && stillLevel(query, alike: true, at: target, was: old, now: fresh)
    }

    private static func here(_ query: String, _ target: VNCBatchPoint, _ lines: [OCRLine]) -> VNCSaysMatch? {
        VNCSays.places(query: query, in: lines).first {
            ($0.x...$0.x + $0.w).contains(target.x) && ($0.y...$0.y + $0.h).contains(target.y)
        }
    }

    /// A player's time is now read as one line with its button, now as another.
    private static func onlyTimes(besides query: String, in text: String) -> Bool {
        let left = VNCSays.normalize(withoutTimes(text)).filter { !$0.isWhitespace && $0 != "/" }
        return left == VNCSays.normalize(query).filter { !$0.isWhitespace }
    }

    private static func letters(_ texts: [String]) -> String { steady(texts.map(withoutTimes)).joined().lowercased() }

    private static func pointed(_ target: VNCBatchPoint, _ lines: [OCRLine]) -> String {
        letters(level(target, lines: lines).filter { on(target, $0) }.map(\.text))
    }

    /// Whether the text nearest to the words was put in place of another. Its numbers may count on beside a single
    /// button, and a hover may show or hide some of the text there.
    private static func moved(_ query: String, _ target: VNCBatchPoint, was: [OCRLine], now: [OCRLine]) -> Bool {
        func near(_ lines: [OCRLine]) -> (text: String, all: String) {
            let level = level(target, lines: lines)
            let all = letters(level.map(\.text))
            let (line, words) = (pointed(target, lines), letters([query]))
            // Read as one line with the words, or beside them.
            let left = words.isEmpty || words.contains(line) ? "" : line.split(separator: words, maxSplits: 1).joined()
            guard left.isEmpty else { return (left, all) }
            let gaps = level.filter { !on(target, $0) && !letters([$0.text]).isEmpty }
                .map { (gap: max($0.x - target.x, target.x - $0.x - $0.w), text: letters([$0.text])) }
            return (gaps.min { $0.gap < $1.gap }?.text ?? "", all)
        }
        let (first, second) = (near(was), near(now))
        if first.text == second.text || first.text.isEmpty || second.text.isEmpty { return false }
        return !second.all.contains(first.text) && !first.all.contains(second.text)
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
