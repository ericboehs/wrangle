import ApplicationServices
import Foundation

/// A plain click by name that presses the control by accessibility and leaves the mouse alone. Which requests may, what
/// is pressed, and what comes of it are decided here, without a screen, so that they can be tested. Whatever is in doubt
/// before the press is a `PressDecline`: then the mouse way does the click, as if nobody had looked.
///
/// Why the mouse does it. For the trace, so none ever holds a name.
public enum PressDecline: String, Error, Equatable, Sendable {
    case off = "turned off"
    case agent = "the agent's click"
    case answered = "a step with a yes"
    case kindOfClick = "not a plain click by name"
    case laterWords = "a later step needs the picture before this one"
    case dialog = "a dialog or prompt is up"
    case menu = "a menu is open"
    case drawsPages = "the app draws web pages"
    case unreadable = "the window cannot be read"
    case cutShort = "the window could not be read whole in time"
    case noName = "nothing has that whole name"
    case several = "more than one thing has that name"
    case otherWindow = "it is not in the window in front"
    case behindSheet = "a sheet is over it"
    case web = "web content"
    case kind = "a kind of control the mouse does"
    case disabled = "a row that is turned off"
    case risky = "the name says more that is risky"
    case generic = "a dialog says something risky or cannot be read"
    case covered = "something else is at its middle"
    case noPress = "it takes no press"
    case selected = "the row is selected already"
    case keysFollow = "a row, and more steps after it"
    case noPicture = "no picture of the window"
    case changed = "it changed while it was read"
    case notTaken = "the app did not take it"
    case otherWords = "the words heard may mean something else"
    case notWritten = "the screen does not show those words on it"
    case asks = "a check of the agent's has a question"

    /// The app's windows were not read, or nothing there has that name. For any other reason something may have it, and then
    /// nothing else is clicked because it sounds like it.
    public var leavesSound: Bool {
        [.off, .agent, .answered, .kindOfClick, .laterWords, .dialog, .menu, .drawsPages, .unreadable, .noName].contains(self)
    }

    /// What may be over in a moment while the step before is still showing: a sheet slides in, a list fills. Nothing was
    /// sent for any of them, so the same click may be tried again.
    public var passes: Bool {
        [.noName, .noPicture, .otherWindow, .behindSheet, .covered, .changed, .unreadable].contains(self)
    }
}

public enum PressRules {
    /// How long a click after another waits for what it names.
    public static let patience = 1.0

    private static func isPlain(_ step: VNCBatchStep) -> Bool {
        if case .click(.says, VNCButton.left.mask, 1) = step.action { step.number == nil && step.expect == nil } else { false }
    }

    /// What the next click by name after this step names, when one is still to come.
    public static func nextClick(in later: [VNCBatchStep]) -> String? {
        later.lazy.compactMap { step in
            if case .click(.says(let query), _, _) = step.action { query } else { nil }
        }.first
    }

    /// The way of the whole request's part that starts with this click. A plain click after it is looked at by itself when
    /// it is its turn. A later step that waits for words needs the picture from before this one, and one by its number what
    /// was new since.
    public static func declines(_ steps: [VNCBatchStep], on: Bool, agent: Bool, answered: Bool) -> PressDecline? {
        guard on else { return .off }
        guard !agent else { return .agent }
        guard !answered else { return .answered }
        guard let step = steps.first, isPlain(step) else { return .kindOfClick }
        let looks = steps.dropFirst().contains { step in
            switch step.action {
            case .type, .key: step.expect != nil
            default: !isPlain(step)
            }
        }
        return looks ? .laterWords : nil
    }

    /// Windows that come and go by themselves and take no click: Wrangle's own panel, and what macOS itself draws in the
    /// corner while the screen is read, which the first picture for a press brings up. Never one of the app in front,
    /// whatever it is called.
    public static func passes(owner: String, ofFrontApp: Bool) -> Bool {
        guard !ofFrontApp else { return false }
        let owner = owner.lowercased()
        return owner.hasPrefix("wrangle") || owner == "window server"
    }

    /// An app whose window holds a browser engine builds its tree only when asked, so a tree that seems whole may lack
    /// the page. `schemes`: the addresses it opens.
    public static func drawsPages(schemes: [String], frameworks: [String]) -> Bool {
        schemes.contains { ["http", "https"].contains($0.lowercased()) }
            || frameworks.contains { name in
                ["electron", "chromium", "webengine", "cef"].contains { name.lowercased().contains($0) }
                    || name.hasSuffix(" Framework.framework")
            }
    }
}

/// When the click after a press may look for what it names. Until the press has done its work, the only control of that
/// name may be the one from before it. The control's own highlight proves nothing, so the effect has to show outside it.
struct PressSettling {
    /// How long the window has to stay the same after the effect.
    static let quiet = 0.25
    private let until: Double
    private let sameName: Bool
    private var showed = false
    private var since = 0.0

    /// `sameName`: the next click names the same as this one, so what is there now cannot be told from what is to come.
    init(pressed: Double, sameName: Bool) {
        until = pressed + VNCSays.staleSeconds
        self.sameName = sameName
    }

    /// One look at the window, which took from `began` to `ended`. `still`: it is as it was at the look before.
    mutating func isOver(effect: Bool, still: Bool, from began: Double, to ended: Double) -> Bool {
        guard ended < until else { return true }
        let first = effect && !showed
        showed = showed || effect
        if first || !still { since = ended }
        return showed && !sameName && began - since >= Self.quiet
    }
}

/// What macOS answered to the press, by what it says about whether the press was sent.
public enum PressAnswer: Equatable, Sendable {
    case sent
    /// Many apps answer so for a press that worked.
    case maybe
    /// Certainly not: the mouse may do it.
    case notSent

    public init(_ error: AXError) {
        switch error {
        case .success: self = .sent
        case .actionUnsupported, .attributeUnsupported: self = .notSent
        // Also a control that is gone, as the press itself may have done that, and whatever is not known here: a second press is worse than none.
        default: self = .maybe
        }
    }
}

public enum PressTarget: Equatable, Sendable {
    case press(Int)
    /// No control in the row has the name: its table is told to select it.
    case select(row: Int, table: Int)
}

public enum PressChoice: Equatable, Sendable {
    case target(PressTarget)
    /// It is there, alone, and turned off: nobody is to click it.
    case turnedOff
    case mouse(PressDecline)
}

extension NamedTree {
    /// What one press works and says so by its role. No pop-up or menu button: the app may not answer until its menu closes.
    static let pressed: Set<String> = ["AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXTab", "AXSwitch", "AXToggle",
                                       "AXDisclosureTriangle"]
    static let tables: Set<String> = ["AXTable", "AXOutline"]

    /// Whether a text is the whole name asked for.
    public static func isWhole(_ query: String, _ text: String) -> Bool { match(query, text) == .exact }

    private func isControl(_ index: Int) -> Bool { nodes[index].presses || Self.controls.contains(nodes[index].role) }

    /// An element and what is around it, up to the row it is in.
    private func inRow(_ index: Int) -> [Int] {
        let chain = [index] + ancestors(of: index)
        guard let row = chain.firstIndex(where: { nodes[$0].role == "AXRow" }) else { return chain }
        return Array(chain[...row])
    }

    /// The one visible thing whose whole name is `query`, in the first window of the tree. The others are only there so
    /// that a second one of that name is noticed.
    public func press(_ query: String, rows allowed: Bool) -> PressChoice {
        guard complete else { return .mouse(.cutShort) }
        let named = nodes.indices.filter { nodes[$0].shown != nil && Self.match(query, anyOf: nodes[$0].names) == .exact }
        guard let first = named.first else { return .mouse(.noName) }
        let controls = Set(named.compactMap { inRow($0).first(where: isControl) })
        let rows = Set(named.compactMap { inRow($0).last }.filter { nodes[$0].role == "AXRow" })
        guard controls.count < 2, rows.count < 2 else { return .mouse(.several) }
        guard let top = controls.first ?? rows.first else { return .mouse(named.count > 1 ? .several : kind(of: first)) }
        // The rest of its row, and what it is in, are no second thing; a title or text elsewhere is.
        let own = Set(within(inRow(top).last { nodes[$0].role == "AXRow" } ?? top) + ancestors(of: top))
        guard named.allSatisfy(own.contains) else { return .mouse(.several) }
        if let why = outOfReach(top) { return .mouse(why) }
        let around = ancestors(of: top)

        guard controls.isEmpty else { return press(control: top, query) }
        guard allowed else { return .mouse(.keysFollow) }
        guard let table = around.first(where: { Self.tables.contains(nodes[$0].role) }),
            !named.contains(where: { FocusGuard.textRoles.contains(nodes[$0].role) })
        else { return .mouse(.kind) }
        guard nodes[top].enabled else { return .mouse(.disabled) }
        // Not the rest of the row, which may hold a message.
        guard Self.unsaid(query, in: named.flatMap { label(of: $0, byHelp: true) }, strict: false) == nil else {
            return .mouse(.risky)
        }
        return .target(.select(row: top, table: table))
    }

    /// On a web page, in another window than the one in front, or behind a sheet.
    private func outOfReach(_ top: Int) -> PressDecline? {
        let around = ancestors(of: top)
        guard !([top] + around).contains(where: { nodes[$0].role == "AXWebArea" }) else { return .web }
        guard (around.last ?? top) == 0 else { return .otherWindow }
        // A mouse click behind a sheet only beeps; a press there may work. An app may draw a dialog as a part of its window.
        let sheets = nodes.indices.filter {
            nodes[$0].shown != nil && (nodes[$0].role == "AXSheet" || ["AXDialog", "AXSystemDialog"].contains(nodes[$0].subrole))
        }
        return sheets.allSatisfy { sheet in
            around.contains(sheet) || !([sheet] + ancestors(of: sheet)).contains(0)
        } ? nil : .behindSheet
    }

    /// A control of a kind that is pressed, with the words as a part of its own name.
    private func hasInside(_ query: String, _ index: Int) -> Bool {
        nodes[index].shown != nil && Self.pressed.contains(nodes[index].role) && Self.match(query, anyOf: nodes[index].names) == .inside
    }

    /// Whether a control may show just `query` though it is called more than that, and nothing is called just that.
    func mayShow(_ query: String) -> Bool {
        complete && !nodes.contains { Self.match(query, anyOf: $0.names) == .exact } && nodes.indices.contains { hasInside(query, $0) }
    }

    /// The control that shows `query` at `place`, the only place on the screen that does, and has it in a longer name for
    /// accessibility. The place must be in that control and touch nothing else that takes a click: no row, no field, no
    /// group around it.
    func press(_ query: String, shownAt place: CGRect) -> PressChoice {
        guard mayShow(query) else { return .mouse(complete ? .noName : .cutShort) }
        let there = nodes.indices.filter { index in
            let node = nodes[index]
            return (isControl(index) || Self.rows.contains(node.role) || Self.isField(node)) && node.shown?.intersects(place) == true
        }
        guard let top = there.first, hasInside(query, top) else { return .mouse(.noName) }
        guard there.count == 1 else { return .mouse(.several) }
        guard nodes[top].shown!.insetBy(dx: -2, dy: -2).contains(place) else { return .mouse(.kind) }
        if let why = outOfReach(top) { return .mouse(why) }
        return press(control: top, query)
    }

    /// What has that whole name in the windows behind the one in front, each with its window.
    func behind(_ query: String) -> [(index: Int, window: Int)] {
        nodes.indices.compactMap { index in
            guard let window = ancestors(of: index).last, window != 0, nodes[index].shown != nil,
                Self.match(query, anyOf: nodes[index].names) == .exact
            else { return nil }
            return (index, window)
        }
    }

    private func kind(of index: Int) -> PressDecline {
        ([index] + ancestors(of: index)).contains { nodes[$0].role == "AXWebArea" } ? .web : .kind
    }

    private func press(control: Int, _ query: String) -> PressChoice {
        let inside = within(control)
        // A group that takes a press may hold other controls, and then the name is only that of a part.
        guard Self.pressed.contains(nodes[control].role) || nodes[control].presses,
            !inside.contains(where: { $0 != control && (isControl($0) || Self.isField(nodes[$0])) }), !Self.isField(nodes[control])
        else { return .mouse(.kind) }
        guard nodes[control].enabled else { return .turnedOff }
        let said = texts(of: control)
        guard Self.unsaid(query, in: said, strict: false) == nil else { return .mouse(.risky) }
        if FocusGuard.isGeneric(said), !harmlessDialog(around: control, query) { return .mouse(.generic) }
        return .target(.press(control))
    }

    private static func isField(_ node: NamedNode) -> Bool {
        FocusGuard.textRoles.contains(node.role) || node.subrole == "AXSecureTextField"
    }

    /// "OK" says nothing of what it does: the dialog around it must be read, and say nothing risky that was not said.
    private func harmlessDialog(around control: Int, _ query: String) -> Bool {
        let around = ancestors(of: control)
        guard let at = FocusGuard.dialogIndex(around.map { (nodes[$0].role, nodes[$0].subrole) }, hasText: { _ in false })
        else { return false }
        let items = within(around[at]).filter { nodes[$0].shown != nil }.map { index in
            FocusGuard.DialogItem(role: nodes[index].role, texts: nodes[index].names + [nodes[index].value],
                                  inControl: ancestors(of: index).contains(where: isControl))
        }
        guard let text = FocusGuard.dialogText(items: items, complete: true, lines: [], title: nodes[around[at]].names)
        else { return false }
        return Self.unsaid(query, in: text, strict: false) == nil
    }

    /// Some native lists expose one pressable leaf per row, with a title and a separate live value.
    /// A message that happens to offer Press is not a row, nor is a web page's custom control.
    public func liveRow(_ query: String, refused: NSRegularExpression? = nil) -> (index: Int, list: Int)? {
        guard complete, !deferred, !query.isEmpty,
              case .target(.press(let index)) = press(query, rows: true),
              nodes[index].shown == nodes[index].frame,
              nodes[index].liveTitle(query, refused: refused), within(index).count == 1,
              !ancestors(of: index).contains(where: { nodes[$0].role == "AXWebArea" || nodes[$0].role == "AXSheet" })
        else { return nil }
        if nodes[index].role == "AXStaticText" {
            guard let row = nodes[index].parent, nodes[row].role == "AXGroup",
                  let list = nodes[row].parent, nodes[list].role == "AXGroup" else { return nil }
            let parts = within(row).dropFirst()
            guard parts.first == index, parts.count >= 2,
                  parts.allSatisfy({ nodes[$0].role == "AXStaticText" && nodes[$0].parent == row }),
                  LookOnce.harmless(texts(of: row), address: nil, refused: refused),
                  nodes.indices.contains(where: { $0 != row && nodes[$0].parent == list && nodes[$0].role == "AXGroup"
                      && nodes[$0].frame.size == nodes[row].frame.size && nodes[$0].frame.minX == nodes[row].frame.minX })
            else { return nil }
            return (index, list)
        }
        for list in ancestors(of: index).prefix(3) {
            if nodes[index].role == "AXButton", !["AXGroup", "AXList", "AXScrollArea", "AXTable", "AXOutline"].contains(nodes[list].role) { continue }
            let peers = within(list).filter { $0 != index && nodes[$0].role == nodes[index].role && nodes[$0].shown != nil }
            if peers.contains(where: { nodes[$0].frame.minX == nodes[index].frame.minX && nodes[$0].frame.width == nodes[index].frame.width }) {
                return (index, list)
            }
        }
        return nil
    }

    /// What is read again right before the press: the row, or else the nearest thing around the control that says more
    /// than it does. A list gives an element to another row as it scrolls, and the row's text tells.
    public func surroundings(of control: Int) -> Int {
        let chain = inRow(control)
        if let row = chain.last, nodes[row].role == "AXRow" { return row }
        let own = Set(within(control))
        for index in ancestors(of: control).prefix(6) {
            guard !ClickPlace.wide.contains(nodes[index].role) else { break }
            let all = within(index)
            guard all.count <= 200 else { break }
            if all.contains(where: { !own.contains($0) && !FocusGuard.nonBlank(nodes[$0].names).isEmpty }) { return index }
        }
        return control
    }

    /// An element and all in it, as reading it alone gives them: in the same order, without what depends on the rest.
    public func part(_ top: Int) -> (indexes: [Int], nodes: [NamedNode]) {
        let indexes = within(top)
        return (indexes, indexes.map { index in
            var node = nodes[index]
            node.parent = nil
            node.shown = nil
            return node
        })
    }
}

// MARK: Pressing

/// The front app as a press needs it: `wrangle-vnc` reads the real one, the tests make one up.
@MainActor
public protocol PressWorld: AnyObject {
    associatedtype Element
    /// The windows on the screen, the one in front and the menus: anything that comes up in between shows here.
    associatedtype Scene: Equatable
    /// All that tells that a press did something, but for the window's picture.
    associatedtype State: Equatable

    /// False when additional checks are tied to the original coordinates.
    var followsRows: Bool { get }
    func scene() -> Scene
    /// A dialog, prompt, menu or modal window, or an app this is not for.
    func blocked() -> PressDecline?
    /// The window in front first, then all else the app shows. The walk gives up in time by itself.
    func read(_ query: String) throws -> (tree: NamedTree, elements: [Element])
    func read(again element: Element, _ query: String) -> (tree: NamedTree, elements: [Element])
    func same(_ one: Element, _ other: Element) -> Bool
    /// What a click at the point would reach, and all it is in, from the inside out.
    func hit(at point: CGPoint) -> [Element]
    func takesPress(_ element: Element) -> Bool
    /// The rows a table says are selected; nil when it does not say, or lets nobody change them.
    func selection(of table: Element) -> [Element]?
    /// Takes the picture from before the press, and waits for it. False when there is none. Asked only when something is
    /// about to be pressed or selected.
    func pictured() async -> Bool
    /// Where the screen's text has the words, as the mouse way reads them: one look, with no wait for them to come up.
    /// Nil when it cannot be read. Asked only when a control sounds like them or has them in its name.
    func written(_ query: String) async -> [Written]?
    /// Whether that picture shows anything at all there.
    func shows(_ box: CGRect) -> Bool
    func checkFront(cellValue: Bool) throws
    /// Shows the user where, and does not wait for it.
    func show(at point: CGPoint)
    func press(_ element: Element) -> PressAnswer
    func select(_ row: Element, in table: Element) -> PressAnswer
    func state(of element: Element, _ query: String) -> State
    func pictureChanged(at point: CGPoint) async -> Bool
    /// The title of the window that was in front.
    func title() -> String?
    /// A new picture of the window in front. `outside`: it differs from the one before the press outside this box and
    /// what a control draws around itself. `still`: it is the same window and picture as at the last look.
    func look(outside box: CGRect) async -> (outside: Bool, still: Bool)
    func pause(_ seconds: Double) async throws
    /// Seconds from any start.
    var clock: Double { get }
}

public enum PressOutcome: Equatable, Sendable {
    /// `remark`: what to add to the line about the step, as nothing shows that it worked. `sounded`: the name pressed in
    /// place of the words heard.
    case pressed(remark: String?, sounded: String? = nil)
    case turnedOff
    case mouse(PressDecline)
}

/// A place on the screen that reads as the words. `alone`: a line of its own.
public struct Written: Equatable, Sendable {
    let box: CGRect
    let alone: Bool
    public init(box: CGRect, alone: Bool) { self.box = box; self.alone = alone }
}

public enum DirectPress {
    /// `--by-sound`: with nothing of that name, the one control that sounds like it may be pressed. `groups`: see
    /// `NamedTree.bySound`.
    public struct Sound: Sendable {
        let groups: Bool
        public init(groups: Bool) { self.groups = groups }
    }

    /// How long the press may take to show something.
    public static let patience = 1.0
    static let interval = 0.05
    /// How long a list may take to show the row as selected.
    static let settling = 0.5
    /// How long looking for covered twins may take.
    static let coverBudget = 0.2
    public static let notSelected = "but the list does not show it as selected"

    /// What another window of the app covers is no second thing of that name: nobody can see it, and a click there would
    /// not reach it. All four corners and the middle must be covered, and by a window that is known.
    /// A twin that was not looked at in time stays one.
    @MainActor
    private static func hideCovered<World: PressWorld>(_ query: String, in tree: inout NamedTree, _ elements: [World.Element], _ world: World) {
        guard tree.complete else { return }
        let deadline = world.clock + coverBudget
        let twins = tree.behind(query)
        let windows = tree.nodes.indices.filter { tree.nodes[$0].parent == nil }
        for (index, window) in twins {
            guard let shown = tree.nodes[index].shown else { continue }
            let box = shown.insetBy(dx: min(2, shown.width / 4), dy: min(2, shown.height / 4))
            let points = [CGPoint(x: box.midX, y: box.midY)]
                + [box.minX, box.maxX].flatMap { x in [box.minY, box.maxY].map { CGPoint(x: x, y: $0) } }
            let covered = points.allSatisfy { point in
                guard world.clock < deadline else { return false }
                let hit = world.hit(at: point)
                return !hit.contains { world.same($0, elements[window]) }
                    && hit.contains { found in windows.contains { $0 != window && world.same(found, elements[$0]) } }
            }
            if covered { tree.nodes[index].shown = nil }
        }
    }

    /// Waits until the press has done its work, as far as anyone can see: see PressSettling.
    @MainActor
    private static func settle<World: PressWorld>(_ settling: PressSettling, outside box: CGRect, _ scene: World.Scene, _ title: String?,
                                                  _ world: World) async throws {
        var settling = settling
        while true {
            let began = world.clock
            let look = await world.look(outside: box)
            let effect = look.outside || world.scene() != scene || world.title() != title
            if settling.isOver(effect: effect, still: look.still, from: began, to: world.clock) { return }
            try await world.pause(interval)
        }
    }

    /// The press for a name. When nothing at all has it and the click is the whole request (`alone`), the screen's text is
    /// read once: the control that shows the words is pressed though it is called more than that, or with `sound`, and the
    /// words nowhere on the screen, the control that sounds like them. Either is read again, checked and pressed like any
    /// other. Whatever is in doubt about it goes the way of a name that is not there: to the mouse, which reads the screen
    /// for longer and may still go by sound.
    @MainActor
    public static func run<World: PressWorld>(_ query: String, rows: Bool, alone: Bool, sound: Sound? = nil, next: String? = nil,
                                              in world: World, lap: (String, Int) -> Void = { _, _ in })
        async throws -> PressOutcome
    {
        let outcome = try await press(query, next: next, cellValues: rows && alone, in: world, lap: lap) { tree, elements in
            hideCovered(query, in: &tree, elements, world)
            return tree.press(query, rows: rows)
        }
        guard outcome == .mouse(.noName), alone else { return outcome }
        var began = world.clock
        func done(_ stage: String) {
            lap(stage, Int(((world.clock - began) * 1000).rounded()))
            began = world.clock
        }
        let scene = world.scene()
        guard let (tree, elements) = try? world.read(query) else { return outcome }
        func sounds(_ tree: NamedTree) -> String? { sound.flatMap { tree.onlyBySound(query, groups: $0.groups) } }
        let name = sounds(tree)
        let shows = tree.mayShow(query)
        done("read again")
        guard name != nil || shows else { return outcome }
        // What is written on the screen comes first, though accessibility knows nothing of it.
        let written = await world.written(query)
        done("screen text")
        // Reading took a moment: the same control must still be the one, in the same windows.
        guard let written, world.scene() == scene else { return outcome }
        let pressed: PressOutcome
        if let name {
            guard written.isEmpty, (try? world.read(query)).flatMap({ sounds($0.tree) }) == name else { return outcome }
            pressed = try await run(name, rows: rows, next: next, in: world, lap: lap)
        } else {
            guard written.count == 1, written[0].alone, case .target(.press(let control)) = tree.press(query, shownAt: written[0].box)
            else { return outcome }
            pressed = try await press(query, next: next, at: written[0].box, in: world, lap: lap) { now, nowElements in
                let choice = now.press(query, shownAt: written[0].box)
                guard case .target(.press(let index)) = choice else { return choice }
                return world.same(nowElements[index], elements[control]) && now.part(index).nodes == tree.part(control).nodes
                    ? choice : .mouse(.changed)
            }
        }
        switch pressed {
        case .pressed(let remark, _): return .pressed(remark: remark, sounded: name)
        case .turnedOff: return outcome
        case .mouse(let why):
            lap("not pressed as \(why.rawValue)", 0)
            return outcome
        }
    }

    /// The press for a whole name alone.
    @MainActor
    public static func run<World: PressWorld>(_ query: String, rows: Bool, next: String? = nil, in world: World,
                                              lap: (String, Int) -> Void = { _, _ in })
        async throws -> PressOutcome
    {
        try await press(query, next: next, in: world, lap: lap) { tree, elements in
            hideCovered(query, in: &tree, elements, world)
            return tree.press(query, rows: rows)
        }
    }

    /// `next`: what the next click by name names, if one is to come; then this returns only once it may be looked for.
    /// `written`: where the screen shows the words, which must not be covered either.
    /// `lap` is told each stage and its milliseconds. Whatever `checkFront` throws goes through; nothing was sent then.
    @MainActor
    private static func press<World: PressWorld>(
        _ query: String, next: String?, at written: CGRect? = nil, cellValues: Bool = false,
        in world: World, lap: (String, Int) -> Void,
        choose: (inout NamedTree, [World.Element]) -> PressChoice
    ) async throws -> PressOutcome {
        var began = world.clock
        func done(_ stage: String) {
            lap(stage, Int(((world.clock - began) * 1000).rounded()))
            began = world.clock
        }
        do {
            let scene = world.scene()
            if let why = world.blocked() { throw why }
            done("look")
            var (tree, elements) = try world.read(query)
            var choice = choose(&tree, elements)
            var byValue = false
            if cellValues, choice == .mouse(.noName) || choice == .mouse(.kind), let target = tree.cellSelection(query) {
                choice = .target(target)
                byValue = true
            }
            done("read")
            let target: PressTarget
            switch choice {
            case .turnedOff: return .turnedOff
            case .mouse(let why): throw why
            case .target(let found): target = found
            }
            let (index, table): (Int, Int?) = switch target {
            case .press(let control): (control, nil)
            case .select(let row, let table): (row, table)
            }
            guard let shown = tree.nodes[index].shown else { throw PressDecline.covered }
            if world.followsRows, next == nil, written == nil, table == nil, tree.nodes[index].liveTitle(query, refused: nil),
               let row = tree.liveRow(query), row.index == index {
                return try await pressLiveRow(query, world: world, list: elements[row.list], scene: scene,
                                              first: elements[index], role: tree.nodes[index].role, box: shown)
            }
            let element = elements[index]
            let point = CGPoint(x: shown.midX, y: shown.midY)
            let around = tree.surroundings(of: index)
            let first = tree.part(around)
            let firstElements = first.indexes.map { elements[$0] }
            // What it is in counts too, as not everything answers a hit itself, but not a whole list or window: that is
            // what a cover without a name of its own reads as.
            let outer = tree.ancestors(of: index).prefix { !ClickPlace.wide.contains(tree.nodes[$0].role) }.map { elements[$0] }

            func isThere() -> Bool { ([point] + (written.map { [CGPoint(x: $0.midX, y: $0.midY)] } ?? [])).allSatisfy(isThere) }
            func isThere(_ point: CGPoint) -> Bool {
                let hit = world.hit(at: point)
                guard let under = hit.first else { return false }
                return hit.contains { world.same($0, element) } || outer.contains { world.same($0, under) }
            }
            func checkSelection() throws {
                guard let table else { return }
                guard let selected = world.selection(of: elements[table]) else { throw PressDecline.noPress }
                guard !selected.contains(where: { world.same($0, element) }) else { throw PressDecline.selected }
            }
            guard isThere() else { throw PressDecline.covered }
            guard table != nil || world.takesPress(element) else { throw PressDecline.noPress }
            try checkSelection()
            done("check")
            guard await world.pictured() else { throw PressDecline.noPicture }
            guard world.shows(shown) else { throw PressDecline.covered }
            done("picture")

            // All again, as the picture and the reading took a moment. Nothing waits from here to the press.
            let (now, nowElements) = world.read(again: elements[around], query)
            let again = now.nodes.isEmpty ? [] : now.part(0).nodes
            guard now.complete, again.count == first.nodes.count, zip(nowElements, firstElements).allSatisfy(world.same) else {
                throw PressDecline.changed
            }
            if again != first.nodes {
                let at = first.indexes.firstIndex(of: index)!
                var on = again
                on[at].enabled = true
                if table == nil, !again[at].enabled, on == first.nodes { return .turnedOff }
                throw PressDecline.changed
            }
            guard isThere() else { throw PressDecline.covered }
            try checkSelection()
            let before = world.state(of: element, query)
            let title = world.title()
            try world.checkFront(cellValue: byValue)
            guard world.scene() == scene else { throw PressDecline.changed }
            done("check again")

            world.show(at: point)
            let answer = table.map { world.select(element, in: elements[$0]) } ?? world.press(element)
            let pressed = world.clock
            done("press")
            guard answer != .notSent else { throw PressDecline.notTaken }

            // Sent, or maybe sent: from here on nothing presses again, whatever is seen.
            let worked: () async -> Bool = if let table {
                { world.selection(of: elements[table]).map { $0.count == 1 && world.same($0[0], element) } ?? false }
            } else {
                { if world.state(of: element, query) != before { true } else { await world.pictureChanged(at: point) } }
            }
            let deadline = world.clock + (table == nil ? patience : settling)
            var poll = world.clock
            var proof = await worked()
            while !proof, world.clock < deadline {
                // Space the starts of checks, not the end of a screenshot and the next check.
                try await world.pause(max(0, interval - (world.clock - poll)))
                poll = world.clock
                proof = await worked()
            }
            done("proof")
            if proof, let next {
                try await settle(PressSettling(pressed: pressed, sameName: NamedTree.isWhole(query, next)), outside: shown, scene, title, world)
                done("settle")
            }
            return .pressed(remark: proof ? nil : table == nil ? VNCBatchReport.nothingChanged : notSelected)
        } catch let why as PressDecline {
            return .mouse(why)
        }
    }
}

/// The lines `this-mac` adds with WRANGLE_CLICK_TRACE=1, for the voice app's trace: the way a click took, and the
/// milliseconds of each stage. Never a name.
public struct PressTrace: Sendable {
    public static let mark = "way: "
    private var stages: [(name: String, milliseconds: Int)] = []

    public init() {}
    public mutating func add(_ stage: String, _ milliseconds: Int) { stages.append((stage, milliseconds)) }

    /// Detail within “strip” or “picture”. These don't restart the clock for the enclosing lap.
    public enum PictureLap: String {
        case windows = "window wait", filter, pointer, shot = "first shot", pixels
    }

    public mutating func picture(_ lap: PictureLap, since start: ContinuousClock.Instant, now: ContinuousClock.Instant = .now) {
        let time = (now - start).components
        add(lap.rawValue, Int(time.seconds) * 1000 + Int((Double(time.attoseconds) / 1e15).rounded()))
    }

    /// Nothing was pressed, and nobody clicked yet either.
    public func line(notPressed why: PressDecline) -> String { line(mouse: why).replacingOccurrences(of: "mouse (", with: "no press (") }

    /// `why`: the reason the mouse did it; nil for a press.
    public func line(mouse why: PressDecline?) -> String {
        Self.mark + (why.map { "mouse (\($0.rawValue))" } ?? "press")
            + stages.map { ", \($0.name) \($0.milliseconds) ms" }.joined()
    }
}
