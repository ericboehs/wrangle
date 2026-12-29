import CoreGraphics
import Foundation

/// A plain click on a web page that finds its control by the name accessibility gives it and reads only the screen's text
/// on that control, not the whole screen. It is for what is certain alone: whatever is in doubt before the button goes
/// down is a `NamesDecline`. A contested name stops at numbered choices; otherwise the screen is read as usual.
///
/// For the trace, so none ever holds a name.
public enum NamesDecline: String, Error, Equatable, Sendable {
    case unreadable = "the window cannot be read"
    case cutShort = "the window could not be read whole in time"
    case loading = "the page is still loading"
    case dialog = "a dialog or sheet is up"
    case menu = "a menu is open"
    case noName = "nothing has that name"
    case offscreen = "one control is out of view"
    case portrait = "only a picture can identify the profile photo"
    case several = "more than one thing says that"
    case competing = "the words could mean more than one control"
    case contested = "more than one web control says that"
    case disabled = "it is turned off"
    case kind = "a kind of control this is not for"
    case notOnPage = "it is not on a web page"
    case partShown = "only a part of it shows"
    case size = "too large or too small"
    case risky = "it says more that is risky"
    case covered = "something else is over those words"

    public static func missedMiddle(whole: Bool, answered: Bool) -> Self {
        whole ? .contested : answered ? .covered : .unreadable
    }

    public func canReadAgain(scrolled: Bool) -> Bool { !scrolled && self != .pageDialog }
    case pageDialog = "a page dialog is open; choose something inside it"
    case noPicture = "no picture of it"
    case unread = "its text could not be read for sure"
    case otherWords = "it shows other words"
    case changed = "it changed"
}

/// The one control a click by its words can only mean, as the tree gave it.
public struct NamedTarget: Equatable, Sendable {
    /// What has the name, and the control it is in: often a link and the text inside.
    public let index: Int
    public let control: Int
    /// All of the control, on the screen.
    public let box: CGRect
    /// The middle of what has the name.
    public let point: CGPoint
    /// Other places contain the query. Neither an icon nor a partial reading can break that tie.
    public let requiresWhole: Bool
    let role: String
    public var requiresLabel: Bool { role == "AXStaticText" || NamedTree.rows.contains(role) }
    /// All that the control and what is in it say of themselves.
    let said: [String]
    /// The tree knows of no text in it, only of a name.
    public let wordless: Bool
}

extension NamedTree {
    /// WebKit can omit the entire background of a modal dialog from the tree,
    /// even though its words are still readable in the picture.
    public var pageDialogs: [Int] {
        nodes.indices.filter { index in
            let node = nodes[index]
            return node.shown != nil && FocusGuard.dialogSubroles.contains(node.subrole)
                && ancestors(of: index).contains { nodes[$0].role == "AXWebArea" }
        }
    }

    /// A canvas or placeholder may have no matching AX name. A bare
    /// document or dialog, however, can be answering for its backdrop.
    public func realPageHit(role: String?, subrole: String?, named: Bool = false) -> Bool {
        guard let role, role != "AXGroup" || named, !["", "AXUnknown", "AXWindow", "AXWebArea", "AXApplication"].contains(role) else { return false }
        return !FocusGuard.dialogSubroles.contains(subrole ?? "")
    }

    /// WebKit may prune the background of showModal() without exposing AXModal.
    /// In that case even the dialog itself can answer for its empty backdrop.
    public func dialogAllows(hitInside: Bool, reachesWords: Bool) -> Bool {
        let dialogs = pageDialogs
        return dialogs.isEmpty || (reachesWords && (hitInside || !dialogs.contains { nodes[$0].modal }))
    }

    /// Ordinary controls. A lone text label has a narrower rule below.
    static let clicked = pressed.union(["AXPopUpButton", "AXMenuButton"])

    private func isOther(_ index: Int) -> Bool {
        let node = nodes[index]
        return Self.controls.contains(node.role) || Self.rows.contains(node.role)
            || FocusGuard.textRoles.contains(node.role) || node.subrole == "AXSecureTextField"
    }

    private func said(of control: Int) -> [String] {
        FocusGuard.nonBlank(within(control).flatMap { nodes[$0].names + [nodes[$0].value, nodes[$0].help] })
    }

    /// Controls of one kind on a page with exactly this name: two links or two buttons. A lone *line* in the full picture is
    /// not a tie-breaker, as the other may share a line with its neighbours. A menu and a link of one name are not here.
    public func rivals(_ query: String) -> [Int] {
        let again = twice()
        var controls = Set<Int>()
        for (index, node) in nodes.enumerated() where node.shown != nil && !again.contains(index) {
            guard Self.match(query, anyOf: node.names) == .exact,
                let control = ([index] + ancestors(of: index)).first(where: isOther),
                Self.clicked.contains(nodes[control].role), ancestors(of: control).contains(where: { nodes[$0].role == "AXWebArea" })
            else { continue }
            controls.insert(control)
        }
        return controls.filter { one in controls.contains { $0 != one && nodes[$0].role == nodes[one].role } }.sorted()
    }

    /// What can account for ink beside a link in a tight navigation bar. Neither the
    /// container nor anything the link draws outside its own bounds is a neighbour.
    public func neighbours(of target: NamedTarget) -> [CGRect] {
        guard target.requiresWhole, let page = ancestors(of: target.control).first(where: { nodes[$0].role == "AXWebArea" })
        else { return [] }
        let band = target.box.insetBy(dx: -target.box.height, dy: 0)
        return nodes.indices.compactMap { i in
            let node = nodes[i]
            // Safari rounds the two sides of a shared edge outwards by up to a point.
            guard let box = node.shown, box.intersects(band), box.intersection(target.box).width <= 1,
                node.role == "AXStaticText" || Self.clicked.contains(node.role),
                !FocusGuard.nonBlank(node.names + [node.value]).isEmpty else { return nil }
            let path = ancestors(of: i)
            return path.contains(page) && !path.contains(target.control) ? box : nil
        }
    }

    /// Extra cells may say an amount or status, never offer another action. The named cell
    /// still holds just the one leaf. Apply this to the fresh row under the pointer too.
    private func plainLabel(_ index: Int, in control: Int, query: String) -> Bool {
        let cell = nodes[index].parent
        let path = ancestors(of: index)
        return within(control).allSatisfy { i in
            if i == index || (path.contains(i) && Self.rows.contains(nodes[i].role)) { return true }
            let node = nodes[i]
            guard nodes[control].role == "AXRow", let cell, nodes[cell].role == "AXCell", nodes[cell].parent == control,
                !node.presses, node.subrole != "AXSecureTextField",
                Self.match(query, anyOf: node.names + [node.value, node.help]) == nil else { return false }
            if node.role == "AXCell" { return node.parent == control }
            guard node.role == "AXStaticText", let parent = node.parent, parent != cell else { return false }
            return nodes[parent].role == "AXCell" && nodes[parent].parent == control
        }
    }

    /// The only control `query` can mean on a page read whole. `loaded`: whether a web area says that it has loaded.
    public func certain(_ query: String, loaded: (Int) -> Bool) -> Result<NamedTarget, NamesDecline> {
        guard complete, !hollow else { return .failure(.cutShort) }
        let shown = nodes.indices.filter { nodes[$0].shown != nil }
        guard !awaitsPage, shown.allSatisfy({ nodes[$0].role != "AXWebArea" || loaded($0) }) else { return .failure(.loading) }
        guard !shown.contains(where: { nodes[$0].role == "AXMenu" }) else { return .failure(.menu) }
        let dialogs = pageDialogs
        let index: Int
        switch choose(query, strict: false) {
        case .found(let found): index = found
        case .several: return .failure(.several)
        case .none: return .failure(dialogs.contains { nodes[$0].modal } ? .pageDialog : .noName)
        case .refused: return .failure(candidates(query).off ? .disabled : .risky)
        }
        let path = [index] + ancestors(of: index)
        if dialogs.contains(where: { nodes[$0].modal }), !dialogs.contains(where: path.contains) { return .failure(.pageDialog) }
        let nearest = path.first(where: isOther)
        let control: Int
        let label = nearest.map { Self.rows.contains(nodes[$0].role) } ?? true
        if label {
            // Only one exact text leaf, never a row's accessible name or the middle of a wide cell.
            // Inspect and subsequently recheck the entire row, including siblings of the cell.
            guard nodes[index].role == "AXStaticText", Self.match(query, anyOf: nodes[index].names) == .exact,
                !path.contains(where: { nodes[$0].role == "AXHeading" || nodes[$0].subrole == "AXSecureTextField" }),
                !path.dropFirst().contains(where: { nodes[$0].presses && !Self.rows.contains(nodes[$0].role) })
            else { return .failure(.kind) }
            control = path.first { nodes[$0].role == "AXRow" } ?? nearest ?? index
            guard plainLabel(index, in: control, query: query)
            else { return .failure(.kind) }
        } else {
            guard let nearest, Self.clicked.contains(nodes[nearest].role), nodes[nearest].subrole != "AXSecureTextField"
            else { return .failure(.kind) }
            control = nearest
        }
        let around = ancestors(of: control), inside = within(control)
        guard around.contains(where: { nodes[$0].role == "AXWebArea" }) else { return .failure(.notOnPage) }
        guard !around.contains(where: { Self.controls.contains(nodes[$0].role) }),
            label || !inside.contains(where: { $0 != control && isOther($0) })
        else { return .failure(.kind) }
        guard inside.allSatisfy({ nodes[$0].enabled }) else { return .failure(.disabled) }
        // Also a heading or plain text, and a tab or window of that name: a person may mean any of them.
        let own = Set(inside).union(twice())
        var requiresWhole = false
        for other in shown where !own.contains(other) {
            let node = nodes[other]
            guard let match = Self.match(query, anyOf: node.names + [node.value, node.help]) else { continue }
            // Browser chrome (for instance New Tab) can contain the phrase too, but never
            // prefer this page over a second page showing the same words.
            let otherPage = ancestors(of: other).first { nodes[$0].role == "AXWebArea" }
            guard match == .inside, !label, otherPage.map(around.contains) ?? true else { return .failure(.several) }
            requiresWhole = true
        }
        if requiresWhole {
            // WebKit can expose words in an overflowing SVG as text *inside* the link.
            // Do not let a full reading that misses them overrule this evidence.
            let frame = nodes[control].frame
            let band = frame.insetBy(dx: -min(20, frame.height * 2 / 3), dy: 0)
            if inside.contains(where: { i in
                guard nodes[i].role == "AXStaticText", let text = nodes[i].shown else { return false }
                return text.intersects(band) && text.intersection(frame).isEmpty
            }) { return .failure(.contested) }
            // Safari can give a link's title only on its text leaf. Never promote one exact part
            // of a longer title, a help string, or an icon whose name can't be checked in pixels.
            let names = FocusGuard.nonBlank(inside.flatMap { nodes[$0].names + [nodes[$0].value] })
            guard !names.isEmpty, names.allSatisfy({ VNCSays.normalize($0) == VNCSays.normalize(query) }),
                inside.contains(where: { nodes[$0].role == "AXStaticText" && nodes[$0].shown != nil }) || nodes[control].titled
            else { return .failure(.several) }
        }
        guard shown.allSatisfy({
            around.contains($0) || !(nodes[$0].role == "AXSheet" || ["AXDialog", "AXSystemDialog"].contains(nodes[$0].subrole))
        }) else { return .failure(.dialog) }
        guard let box = nodes[control].shown, let place = nodes[index].shown, Self.near(box, nodes[control].frame, by: 1),
            Self.near(place, nodes[index].frame, by: 1), box.insetBy(dx: -1, dy: -1).contains(CGPoint(x: place.midX, y: place.midY))
        else { return .failure(.partShown) }
        guard box.width >= 4, box.height >= 4, box.height <= 160 else { return .failure(.size) }
        let said = said(of: control)
        guard Self.unsaid(query, in: said, strict: false) == nil else { return .failure(.risky) }
        let text = inside.contains { at in
            let node = nodes[at]
            guard !FocusGuard.nonBlank(node.names + [node.value]).isEmpty else { return false }
            return ["AXStaticText", "AXHeading"].contains(node.role) || !node.value.isEmpty
                || (node.titled && box.width >= Double(node.names.first?.count ?? 0) * 5)
        }
        return .success(NamedTarget(index: index, control: control, box: box, point: CGPoint(x: place.midX, y: place.midY),
                                    requiresWhole: requiresWhole, role: nodes[control].role, said: said, wordless: !text))
    }

    /// Whether this, which is `target`'s control read again by itself, is still the same in the same place. A hover may
    /// lift it by a few points.
    public func stands(_ target: NamedTarget, _ query: String) -> Bool {
        guard complete, let control = nodes.first else { return false }
        if target.requiresLabel {
            guard readEntireDocument, let leaf = nodes.firstIndex(where: { $0.role == "AXStaticText" && Self.match(query, anyOf: $0.names) == .exact }),
                nodes[leaf].shown?.contains(target.point) == true, plainLabel(leaf, in: 0, query: query) else { return false }
        }
        return control.role == target.role && (!target.requiresWhole || control.frame == target.box)
            && (Self.near(control.frame, target.box, by: ClickPlace.lift + 1)
                || ClickPlace.resized(control.frame, target.box, at: target.point))
            && control.shown?.contains(target.point) == true && nodes.allSatisfy(\.enabled)
            && said(of: 0) == target.said && nodes.contains { Self.names(query, $0) }
    }

    private static func near(_ one: CGRect, _ other: CGRect, by most: CGFloat) -> Bool {
        [one.minX - other.minX, one.minY - other.minY, one.maxX - other.maxX, one.maxY - other.maxY].allSatisfy { abs($0) <= most }
    }
}

public enum NamesFirst {
    /// Which of the app's other windows may show anything beside the one in front. `stack`: all of the app's windows on
    /// the screen, from the front. One that is not in it is read all the same.
    public static func uncovered(_ others: [CGRect], by front: CGRect, stack: [CGRect]) -> [Int] {
        let at = stack.firstIndex { WindowFrames.same($0, front) }
        return others.indices.filter { index in
            guard let at, let place = stack.firstIndex(where: { WindowFrames.same($0, others[index]) }) else { return true }
            return place < at || !front.insetBy(dx: -2, dy: -2).contains(others[index])
        }
    }

    /// The parts of the picture for a control: `small`, whose text is read, and `strip`, the same but as wide as the picture,
    /// to notice what changes level with it. `box`: the control, in pixels. A very low picture sometimes reads as empty, so
    /// neither is lower than 80 points. Nil when the control is not all in the picture.
    public static func areas(of box: CGRect, scale: Double, width: Int, height: Int) -> (small: Framebuffer.Rect, strip: Framebuffer.Rect)? {
        guard CGRect(x: 0, y: 0, width: width, height: height).contains(box) else { return nil }
        let step = max(1, Int(scale.rounded(.up)))
        func span(_ from: CGFloat, _ to: CGFloat, margin: Double, least: Double, all: Int) -> (at: Int, length: Int) {
            let wanted = max(to - from + 2 * margin * scale, least * scale)
            let length = min(all, (Int(wanted.rounded(.up)) + step - 1) / step * step + step)
            let at = min(max(0, Int((from + to - CGFloat(length)) / 2)), all - length)
            return (at / step * step, length)
        }
        let x = span(box.minX, box.maxX, margin: 24, least: 240, all: width)
        let y = span(box.minY, box.maxY, margin: 16, least: 80, all: height)
        return (.init(x: x.at, y: y.at, width: x.length, height: y.length), .init(x: 0, y: y.at, width: width, height: y.length))
    }

    /// Before blanking the neighbours, check a word space on either side for drawing
    /// the page did not account for. Each side may have its own background colour.
    public static func unexplained(beside box: CGRect, in picture: Framebuffer, scale: Double, neighbours: [CGRect]) -> Bool {
        let area = box.integral
        guard !area.isEmpty, CGRect(x: 0, y: 0, width: picture.width, height: picture.height).contains(area) else { return true }
        let gap = Int(min(20 * scale, area.height * 2 / 3).rounded(.up))
        let left = Int(area.minX), right = Int(area.maxX)
        let inset = Int(area.height / 6)
        for columns in [max(0, left - gap)..<left, right..<min(picture.width, right + gap)] {
            var ground: UInt32?
            for y in Int(area.minY) + inset..<Int(area.maxY) - inset {
                for x in columns {
                    let point = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                    if neighbours.contains(where: { $0.contains(point) }) { continue }
                    let pixel = picture.pixels[y * picture.width + x]
                    if let ground, differs(pixel, ground) { return true }
                    if ground == nil { ground = pixel }
                }
            }
        }
        return false
    }

    /// A navigation bar is often read as a single line, with unreliable word boundaries.
    /// Keep every pixel of the control but replace its neighbours with a uniform margin.
    /// Leave coordinates alone so all checks still use the original screen and control.
    public static func isolated(_ box: CGRect, in picture: Framebuffer) -> Framebuffer? {
        let area = box.integral
        guard !area.isEmpty, CGRect(x: 0, y: 0, width: picture.width, height: picture.height).contains(area) else { return nil }
        let x = Int(area.minX), y = Int(area.minY), w = Int(area.width), h = Int(area.height)
        let pixels = picture.cropped(to: .init(x: x, y: y, width: w, height: h)).pixels
        var result = Framebuffer(width: picture.width, height: picture.height)
        result.putImage(x: 0, y: 0, width: picture.width, height: picture.height,
                        pixels: Array(repeating: pixels[0], count: picture.pixels.count))
        result.putImage(x: x, y: y, width: w, height: h, pixels: pixels)
        return result
    }

    /// Isolation must not hide changes beside the control. Compare its entire row, not the
    /// vertical padding for OCR (which can include the browser toolbar above the page).
    public static func unchangedBeside(_ box: CGRect, before: Framebuffer, after: Framebuffer) -> Bool {
        let area = box.integral
        guard before.width == after.width, before.height == after.height, !area.isEmpty,
            CGRect(x: 0, y: 0, width: before.width, height: before.height).contains(area) else { return false }
        let left = Int(area.minX), right = Int(area.maxX)
        for y in Int(area.minY)..<Int(area.maxY) {
            let start = y * before.width
            for x in 0..<before.width where x < left || x >= right {
                if before.pixels[start + x] != after.pixels[start + x] { return false }
            }
        }
        return true
    }

    /// Whether two pictures of the strip look the same to the left and right of the small part.
    public static func alike(_ one: Framebuffer, _ other: Framebuffer, beside small: Framebuffer.Rect) -> Bool {
        let right = small.x + small.width
        return [Framebuffer.Rect(x: 0, y: 0, width: small.x, height: one.height),
                Framebuffer.Rect(x: right, y: 0, width: one.width - right, height: one.height)].allSatisfy {
            $0.width <= 0 || ClickEffect.alike(one.cropped(to: $0), other.cropped(to: $0))
        }
    }

    /// Why what is drawn on the control does not settle it, or nil. The name does not prove what it shows: a link called
    /// "Next" may read "Delete account". `lines`: the text of `picture`; `box`: the control in it, in pixels.
    public static func doubts(_ query: String, lines: [OCRLine], picture: Framebuffer, box: CGRect, scale: Double,
                              wordless: Bool, labelPoint: CGPoint? = nil, requiresWhole: Bool = false,
                              numberedLink: Bool = false) -> NamesDecline? {
        guard !ClickEffect.isBlank(box, in: picture) else { return .covered }
        if let point = labelPoint {
            guard NamedTree.unsaid(query, in: visible(lines, on: box), strict: false) == nil else { return .risky }
            let places = VNCSays.places(query: query, in: lines)
            guard places.count == 1, let match = places.first, match.exact,
                CGRect(x: match.x, y: match.y, width: match.w, height: match.h).contains(point)
            else { return .unread }
        }
        let icon = !requiresWhole && wordless && max(box.width, box.height) <= 64 * scale && box.width <= box.height * 1.5
        guard let read = text(of: lines, on: box, slack: 3 * scale, icon: icon, linkNumber: numberedLink ? query : nil) else { return .unread }
        guard !read.isEmpty else { return icon ? nil : .unread }
        let texts = read.map(\.text)
        guard NamedTree.unsaid(query, in: texts + [texts.joined(separator: " ")], strict: false) == nil else { return .risky }
        if requiresWhole, VNCSays.normalize(texts.joined(separator: " ")) != VNCSays.normalize(query) { return .otherWords }
        // A letter in a drawing is no word, but small words may stand beside it.
        if icon, read.count == 1, drawing(read[0]) { return missed(read, in: picture, box: box, scale: scale) ? .unread : nil }
        guard read.allSatisfy({ $0.confidence >= 0.5 }) else { return .unread }
        guard !VNCSays.places(query: query, in: read).isEmpty else { return .otherWords }
        return missed(read, in: picture, box: box, scale: scale, label: requiresWhole ? nil : labelPoint) ? .unread : nil
    }

    /// A drawing can read as a letter or a couple of marks. Keep confident short words (Go),
    /// and never discard a longer word just because its box looks square.
    private static func drawing(_ line: OCRLine) -> Bool {
        let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let letters = text.filter { $0.isLetter || $0.isNumber }.count
        if text.count <= 2 { return letters < 2 || line.confidence < 0.5 }
        return line.confidence < 0.5 && letters <= 2 && min(line.w, line.h) > 0
            && Double(max(line.w, line.h)) <= 1.5 * Double(min(line.w, line.h))
    }

    /// In the whole picture, keep even faint or partly overlapping words. A missing word box leaves that
    /// word in doubt, not its neighbours whose boxes put them clearly outside the control. A word whose box only grazes
    /// it is a neighbour too: such boxes are often higher than the letters. `grazing`: it counts all the same, for the
    /// agent, which can ask.
    static func visible(_ lines: [OCRLine], on box: CGRect, grazing: Bool = false) -> [String] {
        func touches(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> Bool {
            !box.intersection(CGRect(x: x, y: y, width: max(1, w), height: max(1, h))).isEmpty
        }
        func covers(_ word: (x: Int, y: Int, w: Int, h: Int)) -> Bool {
            let part = box.intersection(CGRect(x: word.x, y: word.y, width: max(1, word.w), height: max(1, word.h)))
            return !part.isEmpty && (grazing || part.width >= min(CGFloat(max(1, word.w)), box.width) / 4
                && part.height >= min(CGFloat(max(1, word.h)), box.height) / 4)
        }
        let read = lines.compactMap { line -> String? in
            guard touches(line.x, line.y, line.w, line.h) else { return nil }
            let tokens = line.text.split(whereSeparator: \.isWhitespace)
            let words = zip(tokens, VNCSays.tokenWordBoxes(line: line)).compactMap { token, boxes -> Substring? in
                guard !boxes.isEmpty else { return token }
                let word = VNCSays.unionBox(boxes, line: line)
                return covers((word.x, word.y, word.w, word.h)) ? token : nil
            }
            return words.isEmpty ? nil : words.joined(separator: " ")
        }
        return read.count > 1 ? read + [read.joined(separator: " ")] : read
    }

    /// A plain click refuses unsaid risks. The agent asks instead, binding its yes to the steadier accessibility texts.
    public static func namedReasons(_ query: String, texts: [String], lines: [OCRLine], on box: CGRect,
                                    refused: NSRegularExpression?) throws -> [String?] {
        let shown = visible(lines, on: box, grazing: refused != nil)
        guard let refused else {
            if let words = NamedTree.unsaid(query, in: shown, strict: false) { throw NamedRefusal(words: words) }
            return []
        }
        return [
            FocusGuard.reason("the text there reads", texts: shown, refused: refused, tagged: texts),
            NamedTree.unsaid(query, in: texts + shown, strict: true).map {
                "the control's name also says \($0) (#\(FocusGuard.tag(texts)))"
            },
        ]
    }

    /// The words on the control. One line may go on to what is beside it. Nil when it is not clear whether a word is on it,
    /// or what it is.
    static func text(of lines: [OCRLine], on box: CGRect, slack: Double, icon: Bool = false,
                     linkNumber: String? = nil) -> [OCRLine]? {
        let on = box.insetBy(dx: -slack, dy: -slack)
        var found: [OCRLine] = []
        for line in lines {
            let place = CGRect(x: line.x, y: line.y, width: max(1, line.w), height: max(1, line.h))
            // Vision can give an icon's mark a box larger than the button itself. Keep it for the risk
            // and single-drawing checks above, even when its edges would make a word uncertain.
            if icon, !on.contains(place), box.contains(CGPoint(x: place.midX, y: place.midY)) {
                if drawing(line) {
                    found.append(line)
                    continue
                }
                if !line.text.contains(where: \.isWhitespace) { return nil }
            }
            let cut = place.intersection(box)
            guard !cut.isNull, cut.height >= place.height / 4, cut.width > 0 else { continue }
            guard line.confidence >= 0.5 || (icon && on.contains(place)) else { return nil }
            if on.contains(place) {
                found.append(line)
                continue
            }
            let tokens = line.text.split(whereSeparator: \.isWhitespace).map(String.init)
            var words: [(text: String, boxes: [OCRWord])] = []
            let groups = VNCSays.tokenWordBoxes(line: line)
            for (i, token) in tokens.enumerated() {
                let boxes = groups[i]
                // Vision reads “ago | 82 comments” without a word box for the separator.
                // Only disregard it between a proven neighbour and the named number.
                if boxes.isEmpty, token == "|", let linkNumber, i > 0, i + 1 < tokens.count,
                    tokens[i + 1] == linkNumber, let left = groups[i - 1].last, let right = groups[i + 1].first,
                    Double(left.x + left.w) < on.minX, Double(right.x) >= on.minX,
                    box.contains(CGPoint(x: right.x + right.w / 2, y: right.y + right.h / 2)) { continue }
                guard !boxes.isEmpty else { return nil }
                let all = VNCSays.unionBox(boxes, line: line)
                let word = CGRect(x: all.x, y: all.y, width: max(1, all.w), height: max(1, all.h))
                let part = word.intersection(on)
                let share = part.isNull ? 0 : part.width * part.height / (word.width * word.height)
                if share > 0.75 { words.append((token, boxes)) } else if share > 0.25 { return nil }
            }
            guard !words.isEmpty else { continue }
            let boxes = words.flatMap(\.boxes), all = VNCSays.unionBox(boxes, line: line)
            found.append(OCRLine(text: words.map(\.text).joined(separator: " "), confidence: line.confidence,
                                 x: all.x, y: all.y, w: all.w, h: all.h, words: boxes))
        }
        return found
    }

    /// Whether something as wide as a word is drawn on the control where no text was read, above, below or beside the lines
    /// that were. An icon beside a word is about as wide as the line is high.
    static func missed(_ read: [OCRLine], in picture: Framebuffer, box: CGRect, scale: Double, label: CGPoint? = nil) -> Bool {
        let inside = box.insetBy(dx: min(3 * scale, box.width / 4), dy: min(3 * scale, box.height / 4))
        guard let high = read.map(\.h).min(), high > 0, let area = Framebuffer.Rect(
            x: Int(inside.minX.rounded(.up)), y: Int(inside.minY.rounded(.up)), width: Int(inside.width), height: Int(inside.height)
        ).clipped(width: picture.width, height: picture.height) else { return true }
        let rows = area.y..<area.y + area.height, columns = area.x..<area.x + area.width
        var counts: [UInt32: Int] = [:]
        for y in rows { for x in columns { counts[picture.pixels[y * picture.width + x] & 0xFFFFFF, default: 0] += 1 } }
        guard let ground = counts.max(by: { ($0.value, $0.key) < ($1.value, $1.key) })?.key else { return true }
        let known = read.map { line in
            let x = line.x - line.h / 2...line.x + max(0, line.w) + line.h / 2
            var top = line.y - line.h * 3 / 10, bottom = line.y + max(0, line.h) + line.h * 3 / 10
            // A status beside the label can sit on a coloured badge. Count solid bands of
            // padding across the word (allow rounded corners), never extend the label itself.
            if let label, !x.contains(Int(label.x)), (line.y...line.y + line.h).contains(Int(label.y)),
                line.w > 0, line.x >= 0, line.x + line.w <= picture.width {
                func solid(_ y: Int) -> Bool {
                    guard rows.contains(y) else { return false }
                    let corner = min(line.w / 4, line.h / 4)
                    let start = y * picture.width + line.x + corner
                    let fill = picture.pixels[start]
                    return differs(fill, ground) && picture.pixels[start..<start + line.w - 2 * corner].allSatisfy { $0 == fill }
                }
                while top > line.y - line.h * 2 / 3 && solid(top - 1) { top -= 1 }
                while bottom < line.y + line.h * 5 / 3 && solid(bottom + 1) { bottom += 1 }
            }
            return (x: x, y: top...bottom)
        }
        // Rows between two edges have the same lines on them.
        let edges = Set([rows.lowerBound, rows.upperBound] + known.flatMap { [$0.y.lowerBound, $0.y.upperBound + 1] })
            .filter { $0 >= rows.lowerBound && $0 <= rows.upperBound }.sorted()
        let gap = max(1, high / 2), most = high * 8 / 5
        for (top, bottom) in zip(edges, edges.dropFirst()) {
            let here = known.filter { $0.y.contains(top) }.map(\.x)
            var start: Int?
            var last = 0
            for x in columns where !here.contains(where: { $0.contains(x) }) {
                guard (top..<bottom).contains(where: { differs(picture.pixels[$0 * picture.width + x], ground) }) else { continue }
                if start == nil || x - last > gap { start = x }
                last = x
                if x - start! >= most { return true }
            }
        }
        return false
    }

    private static func differs(_ a: UInt32, _ b: UInt32) -> Bool {
        let shifts: [UInt32] = [16, 8, 0]
        return shifts.contains { (shift: UInt32) -> Bool in abs(Int((a >> shift) & 0xFF) - Int((b >> shift) & 0xFF)) > 24 }
    }
}
