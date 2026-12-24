import ApplicationServices
import XCTest

@testable import VNCCore

/// An app made up for the tests. Elements are compared by which one they are, as accessibility does, so that a list can
/// give one to another row.
@MainActor
private final class Item {
    var node: NamedNode
    var children: [Item]
    init(_ role: String, _ names: [String] = [], help: String = "", subrole: String = "", in frame: CGRect = CGRect(x: 10, y: 10, width: 80, height: 30),
         enabled: Bool = true, presses: Bool = false, holds children: [Item] = []) {
        node = NamedNode(role: role, subrole: subrole, names: names, help: help, frame: frame, enabled: enabled, presses: presses)
        self.children = children
    }
}

private struct WentAway: Error {}

@MainActor
private final class World: PressWorld {
    var windows: [Item]
    var number = 1
    var prompt: PressDecline?
    var limit = 1000
    var cover: Item?
    /// The cover says nothing of the window it is in.
    var coverAlone = false
    var picture = true, drawn = true, front = true, pressable = true
    var selected: [Item]? = []
    var answer = PressAnswer.sent
    /// What a press does, if anything.
    var works: () -> Void = {}
    /// What happens while the first picture is awaited.
    var meanwhile: () -> Void = {}
    var pictureChanges = false
    private(set) var pictures = 0, presses = 0, selections = 0, pointed: [CGPoint] = []
    var clock = 0.0

    init(_ children: [Item], others: [Item] = []) {
        windows = [Item("AXWindow", ["Botsun"], in: CGRect(x: 0, y: 0, width: 600, height: 500), holds: children)] + others
    }

    func scene() -> Int { number }
    func blocked() -> PressDecline? { prompt }
    private func walk(_ roots: [Item]) -> (tree: NamedTree, elements: [Item]) {
        NamedTree.walk(roots, display: CGRect(x: 0, y: 0, width: 1000, height: 800), limit: limit, expired: { false },
                       read: { ($0.node, $0.children) })
    }
    func read(_ query: String) -> (tree: NamedTree, elements: [Item]) { walk(windows) }
    func read(again element: Item, _ query: String) -> (tree: NamedTree, elements: [Item]) { walk([element]) }
    func same(_ one: Item, _ other: Item) -> Bool { one === other }
    func hit(at point: CGPoint) -> [Item] {
        if let cover { return coverAlone ? [cover] : [cover, windows[0]] }
        func find(_ item: Item) -> [Item]? {
            guard item.node.frame.contains(point) else { return nil }
            return (item.children.lazy.compactMap(find).first ?? []) + [item]
        }
        return windows.lazy.compactMap(find).first ?? []
    }
    func takesPress(_ element: Item) -> Bool { pressable }
    func selection(of table: Item) -> [Item]? { meanwhile(); return selected }
    func pictured() async -> Bool { pictures += 1; meanwhile(); return picture }
    func shows(_ box: CGRect) -> Bool { drawn }
    func checkFront() throws { if !front { throw WentAway() } }
    func show(at point: CGPoint) { pointed.append(point) }
    func press(_ element: Item) -> PressAnswer { presses += 1; works(); return answer }
    func select(_ row: Item, in table: Item) -> PressAnswer { selections += 1; works(); return answer }
    func state(of element: Item, _ query: String) -> [NamedNode] { [element.node] + windows[0].children.map(\.node) }
    func pictureChanged(at point: CGPoint) async -> Bool { pictureChanges }
    func pause(_ seconds: Double) async throws { clock += seconds }
}

@MainActor
final class PressChoiceTests: XCTestCase {
    private func at(_ x: Double, _ y: Double, _ w: Double = 80, _ h: Double = 30) -> CGRect {
        CGRect(x: x, y: y, width: w, height: h)
    }

    private func press(_ world: World, _ query: String = "Rose", rows: Bool = true) async throws -> PressOutcome {
        try await DirectPress.run(query, rows: rows, in: world)
    }

    /// Declined, and nothing was sent or shown.
    private func declines(_ why: PressDecline, _ world: World, _ query: String = "Rose", rows: Bool = true, line: UInt = #line) async throws {
        let outcome = try await press(world, query, rows: rows)
        XCTAssertEqual(outcome, .mouse(why), line: line)
        XCTAssertEqual(world.presses + world.selections, 0, line: line)
        XCTAssertTrue(world.pointed.isEmpty, line: line)
    }

    private func rose(_ children: [Item] = []) -> Item { Item("AXButton", ["Rose"], holds: children) }

    private func row(_ y: Double, _ texts: [String], _ more: [Item] = []) -> Item {
        let said = texts.enumerated().map { Item("AXStaticText", [$1], in: at(20 + 60 * Double($0), y + 5, 50, 20)) }
        return Item("AXRow", in: at(10, y, 200, 30), holds: [Item("AXCell", in: at(10, y, 200, 30), holds: said + more)])
    }

    private func sidebar(_ rows: [Item]) -> Item {
        Item("AXScrollArea", in: at(10, 10, 200, 300), holds: [Item("AXOutline", ["Sidebar"], in: at(10, 10, 200, 300), holds: rows)])
    }

    // MARK: Which requests

    private func steps(_ json: String) throws -> [VNCBatchStep] { try VNCBatch.parse(json, asciiOnly: false) }

    func testOnlyAPlainClickByNameWithNoOtherWordsAfterItIsPressed() throws {
        func why(_ json: String, on: Bool = true, agent: Bool = false, answered: Bool = false) throws -> PressDecline? {
            PressRules.declines(try steps(json), on: on, agent: agent, answered: answered)
        }
        let rose = #"{"action":"click","says":"Rose"}"#
        XCTAssertNil(try why("[\(rose)]"))
        XCTAssertNil(try why(#"[\#(rose),{"action":"type","text":"hi"},{"action":"key","key":"Return"}]"#))
        XCTAssertEqual(try why("[\(rose)]", on: false), .off)
        XCTAssertEqual(try why("[\(rose)]", agent: true), .agent)
        XCTAssertEqual(try why("[\(rose)]", answered: true), .answered)
        XCTAssertNil(try why("[\(rose),\(rose),\(rose)]"))
        XCTAssertEqual(try why(#"[\#(rose),{"action":"click","says":"Lily","number":2}]"#), .laterWords)
        XCTAssertEqual(try why(#"[\#(rose),{"action":"click","says":"Lily","button":"right"}]"#), .laterWords)
        XCTAssertEqual(try why(#"[\#(rose),{"action":"key","key":"Return","expect":"Sent"}]"#), .laterWords)
        for extra in [#""button":"right""#, #""count":2"#, #""number":2"#, #""expect":"Hi""#] {
            XCTAssertEqual(try why(#"[{"action":"click","says":"Rose",\#(extra)}]"#), .kindOfClick, extra)
        }
        XCTAssertEqual(try why(#"[{"action":"key","key":"Return"},\#(rose)]"#), .kindOfClick)
    }

    func testARowIsSelectedOnlyWhenNothingIsTypedAfterIt() throws {
        func may(_ json: String, more: Bool = false) throws -> Bool { PressRules.maySelect(before: try steps(json), more: more) }
        let lily = #"{"action":"click","says":"Lily"}"#
        XCTAssertTrue(PressRules.maySelect(before: [], more: false))
        XCTAssertFalse(PressRules.maySelect(before: [], more: true))
        XCTAssertTrue(try may("[\(lily),\(lily)]"))
        XCTAssertFalse(try may(#"[\#(lily),{"action":"key","key":"Return"}]"#))
        XCTAssertFalse(try may(#"[{"action":"type","text":"hi"}]"#))
    }

    func testOnlyWhatSentNothingIsTriedAgain() {
        for why in [PressDecline.noName, .behindSheet, .changed] { XCTAssertTrue(why.passes, why.rawValue) }
        for why in [PressDecline.notTaken, .several, .risky, .generic, .dialog, .menu, .agent, .answered, .web] {
            XCTAssertFalse(why.passes, why.rawValue)
        }
    }

    func testAppsThatDrawWebPagesAreKnown() {
        XCTAssertTrue(PressRules.drawsPages(schemes: ["HTTPS"], frameworks: []))
        for name in ["Electron Framework.framework", "Google Chrome Framework.framework", "Chromium Embedded Framework.framework",
                     "QtWebEngineCore.framework"] {
            XCTAssertTrue(PressRules.drawsPages(schemes: [], frameworks: [name]), name)
        }
        XCTAssertFalse(PressRules.drawsPages(schemes: ["mailto"], frameworks: ["Sparkle.framework"]))
    }

    // MARK: The answers

    func testOnlyAPressThatWasCertainlyNotSentMayBeTriedAnotherWay() {
        XCTAssertEqual(PressAnswer(.success), .sent)
        for error in [AXError.cannotComplete, .failure, .illegalArgument, .notImplemented, .apiDisabled] {
            XCTAssertEqual(PressAnswer(error), .maybe, "\(error.rawValue)")
        }
        for error in [AXError.actionUnsupported, .attributeUnsupported, .invalidUIElement] {
            XCTAssertEqual(PressAnswer(error), .notSent, "\(error.rawValue)")
        }
    }

    func testAPressThatShowsSomethingIsDone() async throws {
        let button = rose(), world = World([button])
        world.works = { button.node.names = ["Rose, on"] }
        let outcome = try await press(world)
        XCTAssertEqual(outcome, .pressed(remark: nil))
        XCTAssertEqual(world.presses, 1)
        XCTAssertEqual(world.pointed, [CGPoint(x: 50, y: 25)])
        XCTAssertEqual(world.clock, 0)
        let drawn = World([rose()])
        drawn.pictureChanges = true
        let second = try await press(drawn, "rose")
        XCTAssertEqual(second, .pressed(remark: nil))
    }

    func testAYesWithNoEffectIsSaidAndNotPressedAgain() async throws {
        for answer in [PressAnswer.sent, .maybe] {
            let world = World([rose()])
            world.answer = answer
            let outcome = try await press(world)
            XCTAssertEqual(outcome, .pressed(remark: VNCBatchReport.nothingChanged))
            XCTAssertEqual(world.presses, 1)
            XCTAssertEqual(world.clock, DirectPress.patience, accuracy: 0.1)
        }
    }

    func testCannotCompleteThatWorkedIsDone() async throws {
        let world = World([rose()])
        world.answer = .maybe
        world.works = { world.windows[0].children.append(Item("AXSheet", ["Hello"])) }
        let outcome = try await press(world)
        XCTAssertEqual(outcome, .pressed(remark: nil))
        XCTAssertEqual(world.presses, 1)
    }

    func testAPressTheAppDoesNotTakeGoesToTheMouse() async throws {
        let world = World([rose()])
        world.answer = .notSent
        let outcome = try await press(world)
        XCTAssertEqual(outcome, .mouse(.notTaken))
        XCTAssertEqual(world.presses, 1)
        let mute = World([rose()])
        mute.pressable = false
        try await declines(.noPress, mute)
    }

    // MARK: Which control

    func testOnlyTheWholeNameCountsAndNeverTheHelp() async throws {
        try await declines(.noName, World([Item("AXButton", ["Rose Garden"])]))
        try await declines(.noName, World([Item("AXButton", help: "Rose")]))
        let inside = World([Item("AXButton", holds: [Item("AXStaticText", ["Rose"], in: at(20, 15, 40, 20))])])
        inside.pictureChanges = true
        let outcome = try await press(inside)
        XCTAssertEqual(outcome, .pressed(remark: nil))
    }

    func testATwinOfAnyKindGoesToTheMouse() async throws {
        try await declines(.several, World([rose(), Item("AXButton", ["Rose"], in: at(10, 90))]))
        try await declines(.several, World([rose(), Item("AXStaticText", ["Rose"], in: at(10, 90))]))
        let other = Item("AXWindow", ["Two"], in: at(700, 0, 200, 200), holds: [Item("AXButton", ["Rose"], in: at(710, 10))])
        try await declines(.several, World([rose()], others: [other]))
        try await declines(.otherWindow, World([], others: [other]))
        let hidden = World([rose(), Item("AXButton", ["Rose"], in: at(2000, 90))])
        hidden.pictureChanges = true
        let outcome = try await press(hidden)
        XCTAssertEqual(outcome, .pressed(remark: nil))
    }

    func testATwinInAWindowBehindCountsOnlyWhereAnyOfItShows() async throws {
        func behind(_ button: CGRect) -> World {
            World([rose()], others: [Item("AXWindow", ["Two"], in: at(100, 100, 700, 200), holds: [Item("AXButton", ["Rose"], in: button)])])
        }
        let covered = behind(at(200, 150))
        covered.pictureChanges = true
        let outcome = try await press(covered)
        XCTAssertEqual(outcome, .pressed(remark: nil))
        XCTAssertEqual(covered.pointed, [CGPoint(x: 50, y: 25)])
        // Its middle is covered, and its right end is not.
        try await declines(.several, behind(at(550, 150)))
        try await declines(.several, behind(at(650, 150)))
        // Under something that is no window of the app: nobody knows what that is.
        let unknown = behind(at(200, 150))
        unknown.cover = Item("AXGroup")
        unknown.coverAlone = true
        try await declines(.several, unknown)
    }

    func testNoPictureIsBegunForWhatIsNotPressed() async throws {
        let off = World([Item("AXButton", ["Rose"], enabled: false)]), nothing = World([]), list = World([sidebar([row(20, ["Rose"])])])
        list.works = { list.selected = [list.windows[0].children[0].children[0].children[0]] }
        for world in [off, nothing, list] {
            _ = try await press(world)
            XCTAssertEqual(world.pictures, 0)
        }
        XCTAssertEqual(list.selections, 1)
        let button = World([rose()])
        _ = try await press(button)
        XCTAssertEqual(button.pictures, 1)
    }

    func testOnlyWindowsThatTakeNoClickMayComeAndGo() {
        for owner in ["Window Server", "Wrangle Voice", "wrangle-vnc"] { XCTAssertTrue(PressRules.passes(owner: owner), owner) }
        for owner in ["", "UserNotificationCenter", "Finder", "SecurityAgent", "Window"] { XCTAssertFalse(PressRules.passes(owner: owner), owner) }
    }

    func testATreeCutShortGoesToTheMouse() async throws {
        let world = World([rose(), Item("AXButton", ["Lily"], in: at(10, 90))])
        world.limit = 2
        try await declines(.cutShort, world)
    }

    func testBehindASheetNothingIsPressedAndInItOnlyWhatIsThere() async throws {
        let sheet = { (inside: [Item]) in Item("AXSheet", in: self.at(200, 100, 300, 200), holds: inside) }
        try await declines(.behindSheet, World([rose(), sheet([])]))
        let world = World([sheet([Item("AXButton", ["Rose"], in: at(210, 110))])])
        world.pictureChanges = true
        let outcome = try await press(world)
        XCTAssertEqual(outcome, .pressed(remark: nil))
        // A sheet of another window is over nothing here.
        let far = World([rose()], others: [Item("AXWindow", in: at(0, 0, 600, 500), holds: [sheet([])])])
        far.pictureChanges = true
        let second = try await press(far)
        XCTAssertEqual(second, .pressed(remark: nil))
    }

    func testWebContentFieldsPopUpsAndGroupsWithControlsAreLeftToTheMouse() async throws {
        try await declines(.web, World([Item("AXWebArea", in: at(0, 0, 500, 400), holds: [rose()])]))
        try await declines(.web, World([Item("AXWebArea", in: at(0, 0, 500, 400), holds: [Item("AXStaticText", ["Rose"])])]))
        for role in ["AXTextField", "AXPopUpButton", "AXMenuButton", "AXSlider", "AXMenuItem", "AXStaticText"] {
            try await declines(.kind, World([Item(role, ["Rose"])]))
        }
        try await declines(.kind, World([Item("AXTextField", ["Rose"], subrole: "AXSecureTextField")]))
        try await declines(.kind, World([Item("AXGroup", ["Rose"], in: at(10, 10, 200, 90), presses: true, holds: [Item("AXButton", ["Buy"], in: at(20, 20))])]))
    }

    func testARiskyWordNobodySaidGoesToTheMouse() async throws {
        try await declines(.risky, World([rose([Item("AXStaticText", ["Delete"], in: at(20, 15, 20, 20))])]))
        try await declines(.risky, World([Item("AXButton", ["Rose"], help: "Send it")]))
    }

    func testAnOKNeedsADialogThatReadsAndSaysNothingRisky() async throws {
        let ok = Item("AXButton", ["OK"], in: at(210, 210))
        func dialog(_ text: [Item]) -> World { World([Item("AXSheet", in: at(200, 100, 300, 200), holds: text + [ok])]) }
        try await declines(.generic, dialog([]), "OK")
        try await declines(.generic, dialog([Item("AXStaticText", ["Erase the disk?"], in: at(210, 110, 200, 30))]), "OK")
        let plain = dialog([Item("AXStaticText", ["The file is saved."], in: at(210, 110, 200, 30))])
        plain.pictureChanges = true
        let outcome = try await press(plain, "OK")
        XCTAssertEqual(outcome, .pressed(remark: nil))
    }

    func testAControlThatIsTurnedOffIsClickedByNobody() async throws {
        let world = World([Item("AXButton", ["Rose"], enabled: false)])
        let outcome = try await press(world)
        XCTAssertEqual(outcome, .turnedOff)
        let button = rose(), late = World([button])
        late.meanwhile = { button.node.enabled = false }
        let second = try await press(late)
        XCTAssertEqual(second, .turnedOff)
        XCTAssertEqual(world.presses + late.presses, 0)
    }

    // MARK: Right before the press

    func testACoverIsNotPressedThrough() async throws {
        let world = World([rose()])
        world.cover = Item("AXGroup")
        try await declines(.covered, world)
        // One that says nothing of itself reads as the window.
        world.cover = world.windows[0]
        try await declines(.covered, world)
        let late = World([rose()])
        late.meanwhile = { late.cover = Item("AXButton") }
        try await declines(.covered, late)
    }

    func testWhateverComesUpOrMovesMeanwhileStopsThePress() async throws {
        let button = rose()
        for change in [{ button.node.names = ["Lily"] }, { button.node.frame.origin.y += 1 }, { button.node.value = "2" }] {
            let world = World([button])
            world.meanwhile = change
            try await declines(.changed, world)
            button.node = rose().node
        }
        let window = World([rose()])
        window.meanwhile = { window.number = 2 }
        try await declines(.changed, window)
        let dialog = World([rose()])
        dialog.prompt = .dialog
        try await declines(.dialog, dialog)
        let blind = World([rose()])
        blind.picture = false
        try await declines(.noPicture, blind)
        // Accessibility names nothing over it, and the picture shows nothing there.
        let plain = World([rose()])
        plain.drawn = false
        try await declines(.covered, plain)
    }

    func testAnotherAppInFrontStopsTheRequest() async throws {
        let world = World([rose()])
        world.front = false
        do {
            _ = try await press(world)
            XCTFail("pressed")
        } catch { XCTAssertTrue(error is WentAway) }
        XCTAssertEqual(world.presses, 0)
    }

    /// The list gives the very same button to the next row: only the row's text, or only a number in it, is another.
    func testARowUsedAgainForAnotherIsNotPressed() async throws {
        let button = Item("AXButton", ["Open"], in: at(150, 15, 50, 20)), row = row(10, ["Invoice 101"], [button])
        let world = World([sidebar([row])])
        world.meanwhile = { row.children[0].children[0].node.names = ["Invoice 102"] }
        try await declines(.changed, world, "Open")
        // Not a table's row, but a group that says more than the button.
        let text = Item("AXStaticText", ["Invoice 101"], in: at(20, 12, 60, 20))
        let card = Item("AXGroup", in: at(10, 10, 200, 40), holds: [text, Item("AXGroup", in: at(140, 10, 60, 40), holds: [button])])
        let cards = World([card])
        cards.meanwhile = { text.node.names = ["Invoice 102"] }
        try await declines(.changed, cards, "Open")
    }

    // MARK: Rows

    func testARowWithoutAControlOfThatNameIsSelectedAndReadBack() async throws {
        let rose = row(50, ["Rose", "2 new"]), world = World([sidebar([row(10, ["Lily"]), rose])])
        world.works = { world.selected = [rose] }
        let outcome = try await press(world)
        XCTAssertEqual(outcome, .pressed(remark: nil))
        XCTAssertEqual(world.selections, 1)
        XCTAssertEqual(world.presses, 0)
    }

    func testAControlInTheRowIsPressedBeforeTheRowIsSelected() async throws {
        let button = Item("AXButton", ["Rose"], in: at(150, 15, 50, 20)), world = World([sidebar([row(10, ["Rose"], [button])])])
        world.pictureChanges = true
        let outcome = try await press(world, rows: false)
        XCTAssertEqual(outcome, .pressed(remark: nil))
        XCTAssertEqual(world.presses, 1)
        XCTAssertEqual(world.selections, 0)
    }

    func testOnlyThisRowSelectedCountsAndItIsNotTriedAgain() async throws {
        let rose = row(50, ["Rose"]), lily = row(10, ["Lily"])
        for (selected, answer) in [([rose, lily], PressAnswer.sent), ([lily], .maybe), ([], .sent)] {
            let world = World([sidebar([lily, rose])])
            world.answer = answer
            world.works = { world.selected = selected }
            let outcome = try await press(world)
            XCTAssertEqual(outcome, .pressed(remark: DirectPress.notSelected))
            XCTAssertEqual(world.selections, 1)
        }
    }

    func testRowsThatNeedTheMouse() async throws {
        let rose = row(50, ["Rose"])
        let world = World([sidebar([rose])])
        world.selected = [rose]
        try await declines(.selected, world)
        world.selected = nil
        try await declines(.noPress, world)
        world.selected = []
        try await declines(.keysFollow, world, rows: false)
        try await declines(.several, World([sidebar([rose, row(90, ["Rose"])])]))
        try await declines(.kind, World([Item("AXList", in: at(10, 10, 200, 300), holds: [rose])]))
        rose.node.enabled = false
        try await declines(.disabled, World([sidebar([rose])]))
        let field = Item("AXTextField", ["Rose"], in: at(20, 15, 50, 20))
        try await declines(.kind, World([sidebar([row(10, ["Lily"], [field])])]))
        let reused = row(10, ["Rose", "101"]), list = World([sidebar([reused])])
        list.meanwhile = { reused.children[0].children[1].node.names = ["102"] }
        try await declines(.changed, list)
    }

    // MARK: The trace

    func testTheTraceSaysTheWayAndTheTimesAndNoName() async throws {
        var trace = PressTrace()
        let world = World([rose()])
        _ = try await DirectPress.run("Rose", rows: true, in: world, lap: { trace.add($0, $1) })
        XCTAssertEqual(trace.line(mouse: nil),
                       "way: press, look 0 ms, read 0 ms, check 0 ms, check again 0 ms, press 0 ms, proof 1000 ms")
        XCTAssertEqual(PressTrace().line(mouse: .several), "way: mouse (more than one thing has that name)")
    }
}
