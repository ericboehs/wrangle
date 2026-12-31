import CoreGraphics
import Foundation

/// What a window's accessibility tree says is called something, for a click whose words the screen's text does not
/// show: an icon button, or a label too small to read. Pure, so matching and choosing are tested without a screen.
public struct NamedNode: Equatable, Sendable {
    /// Where its parent is in the tree; nil for a window or a menu.
    public var parent: Int?
    public var role: String
    public var subrole: String
    /// Title and description, and the value where that is what it shows (text, a pop-up's choice).
    public var names: [String]
    /// Any other value it has: read out, so judged, but no name. Never a field's, which is the user's own text.
    public var value: String
    /// True when the reader also copied `value` into the last name, for roles where the value is shown.
    public var valueIsName = false
    /// Exact names the element accepts as input, when its spoken description adds status or a preview.
    public var inputLabels: [String] = []
    public var help: String
    public var frame: CGRect
    public var hidden: Bool
    public var enabled: Bool
    /// It takes a press though its role does not say so.
    public var presses: Bool
    public var scrollsByPage = false
    public var modal = false
    /// Its first name is a title, which an app usually draws, unlike a description.
    public var titled = false
    /// The part of it that shows: its frame cut to the window, scroll areas and display around it.
    public var shown: CGRect?

    public init(parent: Int? = nil, role: String, subrole: String = "", names: [String] = [], value: String = "",
                help: String = "", frame: CGRect = .zero, hidden: Bool = false, enabled: Bool = true, presses: Bool = false) {
        self.parent = parent
        self.role = role
        self.subrole = subrole
        self.names = names
        self.value = value
        self.help = help
        self.frame = frame
        self.hidden = hidden
        self.enabled = enabled
        self.presses = presses
    }
}

public struct NamedTree: Sendable {
    public var nodes: [NamedNode] = []
    /// False when the walk was cut short: a name found once may then be there twice.
    public var complete = true
    /// `complete` covers the requested view, not descendants left for a document search.
    public private(set) var deferred = false
    /// Even a well-sized row may hold another name out of view.
    var skippedRows = false
    /// A row without a size of its own was not read into; what is in it may show all the same.
    var hollow = false

    /// Roles that one press works as a whole.
    static let controls = FocusGuard.controlRoles.union([
        "AXTab", "AXDisclosureTriangle", "AXSwitch", "AXToggle", "AXSlider", "AXIncrementor", "AXDockItem"])
    /// Roles a click picks, that may hold other controls.
    static let rows: Set<String> = ["AXRow", "AXCell"]
    /// Whether this may say much more than the name it was found by.
    public static func holdsMore(_ role: String) -> Bool { rows.contains(role) || role == "AXGroup" }
    static let clips: Set<String> = ["AXWindow", "AXScrollArea", "AXSheet"]
    /// These may reach past the window they belong to.
    static let floats: Set<String> = ["AXSheet", "AXPopover", "AXMenu"]
    /// Roles that a click by exact name may land on with nothing to say they take one: an app such as a Catalyst
    /// one gives a list's items as plain groups.
    static let plain: Set<String> = ["AXStaticText", "AXGroup", "AXImage", "AXHeading"]

    public init() {}

    /// Reads the tree under `roots`, breadth first, at most `limit` elements or until `expired`. `read` gives nil
    /// when the app did not answer. A row wholly out of sight is not read into, nor is anything hidden.
    public static func walk<Element>(
        _ roots: [Element], display: CGRect, limit: Int, includeOffscreenRows: Bool = false, visibleFirst: Bool = false, expired: () -> Bool,
        read: (Element) -> (node: NamedNode, children: [Element])?
    ) -> (tree: NamedTree, elements: [Element]) {
        var tree = NamedTree()
        var elements: [Element] = []
        var queue: [(element: Element, parent: Int?, clip: CGRect)] = roots.map { ($0, nil, display) }
        var pages = Set<Int>()
        var next = 0
        while next < queue.count {
            guard next < limit, !expired() else {
                tree.complete = false
                break
            }
            let (element, parent, outer) = queue[next]
            next += 1
            guard let (found, children) = read(element) else {
                tree.complete = false
                continue
            }
            guard !found.hidden else { continue }
            var node = found
            node.parent = parent
            let clip = floats.contains(node.role) ? display : outer
            let cut = node.frame.intersection(clip)
            node.shown = cut.isNull || cut.width < 2 || cut.height < 2 ? nil : cut
            let page = visibleFirst && !includeOffscreenRows && (node.role == "AXWebArea" || parent.map(pages.contains) == true)
            if page { pages.insert(tree.nodes.count) }
            if !page, rows.contains(node.role), node.shown == nil, !includeOffscreenRows || node.frame.width < 2 || node.frame.height < 2 {
                tree.skippedRows = true
                if node.frame.width < 2 || node.frame.height < 2 { tree.hollow = true }
                continue
            }
            tree.nodes.append(node)
            elements.append(element)
            // An ordinary group need not clip its children. Only the viewport
            // clips. An unsized row can still contain a visible control.
            let sized = node.frame.width >= 2 && node.frame.height >= 2
            if page, sized, cut.isEmpty, !children.isEmpty {
                tree.deferred = true
                continue
            }
            let inside = (clips.contains(node.role) || (page && node.role == "AXWebArea")) && sized && !cut.isNull ? cut : clip
            queue += children.map { ($0, tree.nodes.count - 1, inside) }
        }
        return (tree, elements)
    }

    // MARK: Choosing

    public enum Choice: Equatable, Sendable {
        case found(Int)
        case several([Int])
        case none(String?)
        /// It is there and is not to be clicked: nobody else is to try either.
        case refused(String)
    }

    /// Words with the punctuation around each left out: "Build 5 · Update" says "update".
    static func words(_ text: String) -> [String] {
        VNCSays.normalize(text).split(separator: " ")
            .map { VNCSays.normalize($0.trimmingCharacters(in: .punctuationCharacters.union(.symbols))) }
            .filter { !$0.isEmpty }
    }

    enum Match: Equatable { case exact, inside }

    /// A text made ready to compare, for one that is compared many times.
    struct Said {
        let words: [String]
        let whole: String
        let folded: [String]?
        init(_ text: String) {
            words = NamedTree.words(text)
            folded = LabelNumbers.possible(words) ? LabelNumbers.fold(words).tokens : nil
            whole = words.isEmpty ? VNCSays.normalize(text) : ""
        }
    }

    static func match(_ query: String, _ text: String) -> Match? { match(Said(query), Said(text)) }

    static func match(_ query: Said, _ text: Said) -> Match? {
        if let literal = literalMatch(query, text) { return literal }
        guard query.folded != nil, text.folded != nil else { return nil }
        return literalMatch(query, text, fold: true)
    }

    private static func literalMatch(_ query: Said, _ text: Said, fold: Bool = false) -> Match? {
        let wanted = fold ? query.folded ?? query.words : query.words
        let there = fold ? text.folded ?? text.words : text.words
        // A name that is only a sign, such as "+".
        if wanted.isEmpty || there.isEmpty {
            return wanted.isEmpty && there.isEmpty && !query.whole.isEmpty && query.whole == text.whole ? .exact : nil
        }
        if wanted == there { return .exact }
        guard there.count > wanted.count else { return nil }
        return (0...(there.count - wanted.count)).contains { Array(there[$0..<($0 + wanted.count)]) == wanted }
            ? .inside : nil
    }

    /// Whether its name or help has the words.
    public static func names(_ query: String, _ node: NamedNode) -> Bool {
        match(query, anyOf: node.names + [node.help]) != nil
    }

    /// Whether to ask the app if it takes a press: its role does not say, and it has a name to be judged by.
    public static func mayPress(_ query: String, _ node: NamedNode) -> Bool {
        if controls.contains(node.role) || rows.contains(node.role) {
            // A live row's title is only trusted when its button really takes a press.
            return node.role == "AXButton" && names(query, node)
        }
        return names(query, node)
            || (["AXGroup", "AXImage"].contains(node.role) && !FocusGuard.nonBlank(node.names + [node.help]).isEmpty)
    }

    static func match(_ query: String, anyOf texts: [String]) -> Match? { match(Said(query), anyOf: texts.map(Said.init)) }

    static func match(_ query: Said, anyOf texts: [Said]) -> Match? {
        let found = texts.compactMap { match(query, $0) }
        return found.contains(.exact) ? .exact : found.first
    }

    func ancestors(of index: Int) -> [Int] {
        var found: [Int] = []
        var at = nodes[index].parent
        while let here = at {
            found.append(here)
            at = nodes[here].parent
        }
        return found
    }

    /// What a click on the element presses: itself or the nearest thing around it that takes one.
    public func control(of index: Int) -> Int? {
        ([index] + ancestors(of: index)).first {
            let node = nodes[$0]
            return node.presses || Self.controls.contains(node.role) || Self.rows.contains(node.role)
                || FocusGuard.textRoles.contains(node.role)
        }
    }

    /// One press works all of it, whatever is inside. A row, or a group that takes a press, may hold other controls.
    private func isWhole(_ index: Int) -> Bool {
        Self.controls.contains(nodes[index].role) || FocusGuard.textRoles.contains(nodes[index].role)
    }

    func within(_ top: Int) -> [Int] { nodes.indices.filter { $0 == top || ancestors(of: $0).contains(top) } }

    /// Everything the element, what it is in and what is in that say of themselves, help included: what an agent's
    /// click on it is judged by.
    public func texts(of index: Int) -> [String] {
        let top = control(of: index) ?? index
        return FocusGuard.nonBlank(within(top).flatMap { nodes[$0].names + [nodes[$0].value, nodes[$0].help] })
    }

    /// The label a click is about: the whole button's, but only the named part of a row, which may hold a message.
    func label(of index: Int, byHelp: Bool) -> [String] {
        let control = control(of: index) ?? index
        let inside = isWhole(control) ? within(control) : Array(Set(within(index) + [control])).sorted()
        return FocusGuard.nonBlank(inside.flatMap { nodes[$0].names + (byHelp ? [nodes[$0].help] : []) })
    }

    /// The name to show for it.
    public func name(of index: Int, for query: String) -> String {
        let node = nodes[index]
        return node.names.first { Self.match(query, $0) == .exact } ?? node.names.first { Self.match(query, $0) != nil }
            ?? node.help
    }

    /// The elements of the best kind that `query` names: by its whole name before by words of it, what takes a click
    /// before what only shows text, and any name before help. One button and the text in it are one element.
    func candidates(_ query: String) -> (found: [Int], byHelp: Bool, off: Bool) {
        candidates(Said(query), said: nodes.map { ($0.names.map(Said.init), Said($0.help)) }, twice: twice())
    }

    /// What a table gives a second time, by column, when it gave the same cell in a row. A row out of sight is not read
    /// into, but a cell of it may show: that one is there by its column alone.
    func twice() -> Set<Int> {
        guard nodes.contains(where: { $0.role == "AXColumn" }) else { return [] }
        struct Cell: Hashable { let table: Int; let x, y, w, h: Double }
        func cell(_ index: Int, of table: Int) -> Cell {
            let frame = nodes[index].frame
            return Cell(table: table, x: frame.minX, y: frame.minY, w: frame.width, h: frame.height)
        }
        var read = Set<Cell>(), found = Set<Int>()
        for (index, node) in nodes.enumerated() {
            if let row = node.parent, nodes[row].role == "AXRow", let table = nodes[row].parent { read.insert(cell(index, of: table)) }
        }
        // A parent always comes before what is in it.
        for (index, node) in nodes.enumerated() {
            if let parent = node.parent, found.contains(parent) {
                found.insert(index)
            } else if let column = node.parent, nodes[column].role == "AXColumn", let table = nodes[column].parent,
                read.contains(cell(index, of: table)) {
                found.insert(index)
            }
        }
        return found
    }

    typealias Texts = (names: [Said], help: Said)

    func candidates(_ query: Said, said: [Texts], twice: Set<Int>) -> (found: [Int], byHelp: Bool, off: Bool) {
        let numbered = query.folded != nil
        var tiers = Array(repeating: [Int](), count: numbered ? 8 : 4)
        var off = tiers.count
        for (index, node) in nodes.enumerated() where node.shown != nil && node.subrole != "AXSecureTextField" {
            let named = Self.match(query, anyOf: said[index].names)
            guard !twice.contains(index), named != nil || Self.match(query, said[index].help) != nil else { continue }
            let control = control(of: index)
            var tier: Int
            switch (named, control) {
            case (.exact, .some): tier = 0
            case (.exact, nil) where Self.plain.contains(node.role): tier = 1
            case (.inside, .some): tier = 2
            case (nil, .some(index)): tier = 3
            default: continue
            }
            if numbered {
                let texts = named == nil ? [said[index].help] : said[index].names
                if !texts.contains(where: { Self.literalMatch(query, $0) != nil }) { tier += 4 }
            }
            if !node.enabled || control.map({ !nodes[$0].enabled }) == true {
                off = min(off, tier)
                continue
            }
            tiers[tier].append(index)
        }
        let at = tiers.firstIndex { !$0.isEmpty } ?? tiers.count
        // "Update" that is turned off is not "Update All".
        guard at < tiers.count, at <= off else { return ([], false, off < tiers.count) }
        var pressed: Set<Int> = []
        let around = Set(tiers[at].flatMap(ancestors(of:)))
        let inner = tiers[at].filter { !around.contains($0) }
        let found = inner.filter { index in
            guard let control = control(of: index), isWhole(control) else { return true }
            return pressed.insert(control).inserted
        }
        return (found, at % 4 == 3, false)
    }

    public func choose(_ query: String, strict: Bool) -> Choice {
        let (found, byHelp, off) = candidates(query)
        guard let first = found.first else {
            if off { return .refused("what has that name is turned off") }
            return .none(complete ? nil : Self.unread)
        }
        // Nobody may have seen the rest of the name. An agent's click asks about it; a plain one has nobody to ask,
        // and one of several is no reason to hand it on to the agent either.
        if !strict, let words = unsaid(query, among: found, byHelp: byHelp) {
            return .refused(NamedRefusal(words: words).note)
        }
        guard found.count == 1 else { return .several(found) }
        guard complete else { return .none(Self.unread) }
        return .found(first)
    }

    /// The names of what a click may press, for one the recognizer spelled as other words. Of a row only the first text:
    /// what follows may be a message. `groups`: a labelled group counts too; not in a chat, where it may be a message.
    func spokenNames(groups: Bool = true) -> [String] {
        var rows = Set<Int>()
        return nodes.indices.flatMap { index -> [String] in
            let node = nodes[index]
            guard node.shown != nil, node.enabled, !FocusGuard.textRoles.contains(node.role), node.subrole != "AXSecureTextField",
                !names(of: node).isEmpty
            else { return [] }
            let names = names(of: node)
            let around = ancestors(of: index)
            // A table gives its cells a second time, by column.
            guard !around.contains(where: { nodes[$0].role == "AXColumn" }) else { return [] }
            guard let control = control(of: index) else {
                // A Catalyst app gives the items of a sidebar as plain groups. On a web page one is any piece of it.
                let page = around.contains { nodes[$0].role == "AXWebArea" }
                return groups && node.role == "AXGroup" && !page ? names : []
            }
            guard nodes[control].enabled, !FocusGuard.textRoles.contains(nodes[control].role) else { return [] }
            guard groups || nodes[control].role != "AXGroup" else { return [] }
            guard Self.rows.contains(nodes[control].role) else { return names }
            // A row may have a cell for each of its texts.
            let row = ([index] + around).first { nodes[$0].role == "AXRow" } ?? control
            return rows.insert(row).inserted ? names : []
        }
    }

    private func names(of node: NamedNode) -> [String] { FocusGuard.nonBlank(node.names) }

    /// What `query` sounds like when nothing has it as its name: the element to click and its name, and the names that
    /// come near. Nothing to click in a tree that was not read whole, as another may sound just like it.
    public func bySound(_ query: String, groups: Bool = true) -> (found: (index: Int, name: String)?, near: [String]) {
        switch SoundMatch.choose(query, among: spokenNames(groups: groups)) {
        case .clear(let name): (sure(name), [name])
        case .likely(let names): (nil, names)
        }
    }

    /// The name to press for `query` when nothing has it in any way: not whole, in part, in its help or turned off.
    func onlyBySound(_ query: String, groups: Bool) -> String? {
        guard complete, choose(query, strict: false) == .none(nil) else { return nil }
        return bySound(query, groups: groups).found?.name
    }

    private func sure(_ name: String) -> (index: Int, name: String)? {
        guard complete,
            case .found(let index) = choose(name, strict: false),
            // All the button says of itself, its help too.
            label(of: index, byHelp: true).allSatisfy(SoundMatch.harmless),
            Self.match(name, anyOf: nodes[index].names) == .exact
        else { return nil }
        // Turned off controls were left out by `choose`.
        return (index, name)
    }

    private func unsaid(_ query: String, among found: [Int], byHelp: Bool) -> String? {
        found.lazy.compactMap { Self.unsaid(query, in: self.label(of: $0, byHelp: byHelp), strict: false) }.first
    }

    /// Background windows may nominate controls, never prose, help text, or partial labels.
    public func visibleControls(_ query: String, sound: Bool) -> [Int] {
        guard complete else { return [] }
        let (names, help, _) = candidates(query)
        let exact = names.filter { index in
            guard !help, let owner = control(of: index), !FocusGuard.textRoles.contains(nodes[owner].role) else { return false }
            return Self.match(query, anyOf: nodes[index].names) == .exact
        }
        if !exact.isEmpty || !sound { return exact }
        guard let (index, _) = bySound(query, groups: false).found, control(of: index) != nil else { return [] }
        return [index]
    }

    /// A risky word the click did not say, in the name of any one thing it may have meant.
    public func warning(_ query: String) -> String? {
        let (found, byHelp, _) = candidates(query)
        return unsaid(query, among: found, byHelp: byHelp)
    }

    static let unread = "the window could not be read whole by accessibility"

    /// When the screen says the words in several places: the one element whose whole name they are, provided it is at
    /// one of those places and the tree accounts for every other one as something that takes no click.
    public func settle(_ query: String, among places: [CGPoint]) -> Int? {
        guard complete else { return nil }
        let named = nodes.indices.filter { nodes[$0].shown != nil && Self.match(query, anyOf: nodes[$0].names) != nil }
        let pressed = named.filter { control(of: $0) != nil }
        guard case .found(let one) = choose(query, strict: false), let control = control(of: one),
            Self.match(query, anyOf: nodes[one].names) == .exact,
            pressed.allSatisfy({ self.control(of: $0) == control }),
            isWhole(control) || Self.rows.contains(nodes[control].role) && nodes[one].role == "AXStaticText",
            let box = nodes[isWhole(control) ? control : one].shown
        else { return nil }
        let others = places.filter { !box.contains($0) }
        let known = others.allSatisfy { place in
            named.contains { !pressed.contains($0) && Self.plain.contains(nodes[$0].role) && nodes[$0].shown!.contains(place) }
        }
        return others.count < places.count && known ? one : nil
    }

    // MARK: Buttons without words

    /// The window's own buttons, which are no business of a page.
    private static let windowButtons: Set<String> = [
        "AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton", "AXToolbarButton"]
    public static let mostWordless = 40
    static let wordlessLength = 60

    public struct Wordless: Equatable, Sendable {
        public let name: String
        public let box: CGRect
        /// Which of several it is, as "click the second" counts them; nil when it is the only one of that name.
        public let number: Int?
    }

    /// Controls that show no words, such as an icon or a picture to click, by the names they have for a screen reader:
    /// a picture of the window does not tell what they are called. From the top, then the left. Never a field, a row or
    /// anything in one that is only read out, which may be a message. Each is what a click by its name, or by that and its
    /// number, finds. `expired`: no time is left, so what is found by then is all.
    public func wordless(expired: () -> Bool = { false }) -> [Wordless] {
        let twice = twice()
        let texts = Set(nodes.indices.filter {
            ["AXStaticText", "AXHeading"].contains(nodes[$0].role) && nodes[$0].shown != nil && !nodes[$0].names.isEmpty
        }.flatMap(ancestors(of:)))
        var names: [Int: String] = [:]
        for (index, node) in nodes.enumerated() {
            guard let box = node.shown, node.enabled, Self.controls.contains(node.role), !Self.windowButtons.contains(node.subrole),
                !FocusGuard.textRoles.contains(node.role), !texts.contains(index), !twice.contains(index),
                let name = FocusGuard.nonBlank(node.names + [node.help]).first,
                // Counted so, as one letter may carry thousands of marks that do not show.
                name.unicodeScalars.count <= Self.wordlessLength
            else { continue }
            let line = FocusGuard.quoteLine(name).split(separator: " ").joined(separator: " ")
            // A title too long for its button is not drawn on it.
            let drawn = node.titled && box.width >= Double(line.count) * 5
            if !drawn, !line.isEmpty { names[index] = line }
        }
        // Each text once, and only the start of a long one: then no number is given, as a click reads all of it.
        var cut = false
        func ready(_ text: String, _ node: NamedNode) -> Said {
            let start = text.unicodeScalars.prefix(200)
            if start.endIndex != text.unicodeScalars.endIndex, node.shown != nil { cut = true }
            return Said(String(String.UnicodeScalarView(start)))
        }
        var said: [Texts] = []
        for node in nodes {
            guard !expired() else { return [] }
            said.append((node.names.map { ready($0, node) }, ready(node.help, node)))
        }
        var counted: [String: (same: [Int], sure: Bool)] = [:]
        var list: [Wordless] = []
        for index in inOrder(Array(names.keys)).prefix(Self.mostWordless) {
            guard !expired() else { break }
            let name = names[index]!
            if counted[name] == nil {
                let query = Said(name)
                let same = inOrder(candidates(query, said: said, twice: twice).found).map { control(of: $0) ?? $0 }
                // Where the name stands anywhere else, a number may count that too, and what was not read is not counted.
                let elsewhere = same.count > 1 && nodes.indices.contains {
                    nodes[$0].shown != nil && !twice.contains($0) && !same.contains($0)
                        && Self.match(query, anyOf: said[$0].names + [said[$0].help]) != nil
                        && !ancestors(of: $0).contains(where: same.contains)
                }
                counted[name] = (same, complete && !cut && !elsewhere)
            }
            guard let (same, sure) = counted[name], let at = same.firstIndex(of: index), let box = nodes[index].shown else { continue }
            list.append(Wordless(name: name, box: box, number: same.count > 1 && sure ? at + 1 : nil))
        }
        return list
    }

    /// After a picture: `icons [["Open user navigation menu",1398,652],["More",20,30,2],…]`, each with its middle in
    /// screen points, and which one it is of several.
    public static func wordlessLine(_ found: [Wordless]) -> String? {
        let list: [[Any]] = found.map { [$0.name, Int($0.box.midX.rounded()), Int($0.box.midY.rounded())] + ($0.number.map { [$0] } ?? []) }
        guard !list.isEmpty, let json = try? JSONSerialization.data(withJSONObject: list, options: [.withoutEscapingSlashes])
        else { return nil }
        return "icons " + String(decoding: json, as: UTF8.self)
    }

    /// Whether nothing else the window tells of is at the point: only the control, what it is in and what is in it.
    public func alone(_ control: Int, at point: CGPoint) -> Bool {
        guard complete, !hollow, nodes[control].shown?.contains(point) == true else { return false }
        let around = Set(ancestors(of: control)), twice = twice()
        return nodes.indices.allSatisfy { index in
            let node = nodes[index]
            // A column is only how a table tells of its cells.
            guard node.shown?.contains(point) == true, index != control, !around.contains(index), !twice.contains(index),
                node.role != "AXColumn",
                !ancestors(of: index).contains(control) else { return true }
            // A plain group is only how a page is laid out, unless it is a dialog.
            return node.role == "AXGroup" && !node.presses && !node.subrole.contains("Dialog") && node.names.isEmpty
        }
    }

    /// A web page is there, but nothing of it yet.
    public var awaitsPage: Bool {
        nodes.indices.contains { page in
            nodes[page].role == "AXWebArea" && nodes[page].shown != nil && !nodes.contains { $0.parent == page }
                && !ancestors(of: page).contains { nodes[$0].role == "AXWebArea" }
        }
    }

    /// As "the second" counts them: from the top, then the left. A few points up or down are the same row.
    public func inOrder(_ found: [Int]) -> [Int] {
        let box = { (index: Int) in self.nodes[index].shown ?? .zero }
        var rows: [[Int]] = []
        for index in found.sorted(by: { (box($0).midY, box($0).midX) < (box($1).midY, box($1).midX) }) {
            if let first = rows.last?.first, box(index).midY - box(first).midY <= min(10, box(first).height / 2) {
                rows[rows.count - 1].append(index)
            } else {
                rows.append([index])
            }
        }
        return rows.flatMap { $0.sorted { box($0).midX < box($1).midX } }
    }

    // MARK: Words nobody said

    private static let risky = [
        "move[[:space:]]+to[[:space:]]+bin", "empty[[:space:]]+bin", "force[[:space:]-]+push",
        "revoke", "terminate", "donate", "wipe", "roll[[:space:]]+back", "clear[[:space:]]+(?:history|data)",
        "block[[:space:]]+(?:user|sender|contact|caller|this|and[[:space:]]+report)",
        "(?:book|reserve)[[:space:]]+now", "place[[:space:]]+bid", "start[[:space:]]+(?:free[[:space:]]+)?trial",
        "make[[:space:]]+(?:public|private)", "transfer[[:space:]]+ownership",
        "delete", "remove", "erase", "empty", "trash", "discard", "reset", "clear", "archive", "don['’]t\\s+save", "send",
        "submit", "post", "reply", "publish", "repost", "retweet", "buy", "pay", "purchase", "order", "check\\s*out",
        "subscribe", "unsubscribe", "transfer", "install", "uninstall", "allow", "always", "trust", "authorize",
        "shut\\s+down", "restart", "force\\s+quit", "quit", "sign[\\s-]*out", "log[\\s-]*out", "merge", "deploy", "approve", "accept", "run",
        "confirm", "connect", "enable", "disable", "cut", "paste", "retry", "regenerate",
        "(?:cancel|end|close|deactivate)[[:space:]]+(?:[^[:space:]]+[[:space:]]+){0,4}(?:subscription|membership|account|trial|booking|reservation|appointment)s?",
        "cancel[[:space:]]+(?:[^[:space:]]+[[:space:]]+){0,4}plan",
    ]
    private static func pattern(_ words: [String]) -> NSRegularExpression {
        try! NSRegularExpression(pattern: #"(?i)\b(?:"# + words.joined(separator: "|") + #")\b"#)
    }
    /// What approves or starts something in the Claude and ChatGPT apps, as the agent's guard lists it, and is asked
    /// about there in the button itself. A plain click only knows the words said, so a name with one stops it.
    static let approvals = [
        "approve", "accept", "agree", "allow", "always", "run", "execute", "proceed", "confirm", "continue", "connect",
        "enable", "yes", "ok", "okay", "retry", "regenerate", "try\\s+again",
    ]
    private static let risks = pattern(risky + approvals)
    /// An agent may not open files in Finder; its guard reads only the words of the click.
    private static let strictRisks = pattern(risky + ["open", "copy"])

    /// Risky words of a name that the click did not say, quoted. A click by the words on the screen shows the user
    /// the line it is on; an accessibility name may be nowhere to be seen. Only a risk said in full counts as said:
    /// "log" is not "Log Out", nor "save" "Don't Save".
    public static func unsaid(_ query: String, in texts: [String], strict: Bool) -> String? {
        let pattern = strict ? strictRisks : risks
        let said = Set(phrases(pattern, in: query))
        let left = texts.flatMap { text in
            phrases(pattern, in: text, key: { $0 }).filter { !said.contains(plain($0)) }
        }
        return FocusGuard.risky(left, refused: pattern)
    }

    private static func plain(_ phrase: String) -> String { phrase.lowercased().filter { $0.isLetter || $0.isNumber } }

    private static func phrases(_ pattern: NSRegularExpression, in text: String, key: (String) -> String = plain) -> [String] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text).map { key(String(text[$0])) } }
    }
}

/// A name can still be refused after it was picked, including when the pointer arrives.
public struct NamedRefusal: Error {
    let words: String
    public var note: String { "what has that in its name also says \(words); say its whole name" }
}

/// What looking by name came to, and why when it found nothing to click.
public struct NamedFind: Sendable {
    public var decision: VNCSaysDecision
    public var note: String?
    /// A check refused it, so the request is not handed on to anyone.
    public var refused: Bool
    /// Several are places as `number` counts them: in the whole picture, by what it says.
    public var numbered: Bool
    public init(_ decision: VNCSaysDecision, note: String? = nil, refused: Bool = false, numbered: Bool = false) {
        self.decision = decision
        self.note = note
        self.refused = refused
        self.numbered = numbered
    }
}
