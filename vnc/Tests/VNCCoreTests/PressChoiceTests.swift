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
    var followsRows = true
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
    var pictureTime = 0.0
    /// Where the screen's text has the words, how often that was asked, and what happens while it is read.
    var written: [Written]? = []
    var reading: () -> Void = {}
    private(set) var looks = 0
    /// What the window shows outside the control that is pressed, and all it shows.
    var elsewhere = 0, drawing = 0
    /// What happens at a time, each once.
    var later: [(at: Double, does: () -> Void)] = []
    var heading = "Botsun"
    /// How long the app takes to answer what is at a point.
    var hitTakes = 0.0
    private var before = 0, last: Int?
    private(set) var pictures = 0, presses = 0, selections = 0, pointed: [CGPoint] = [], pressed: [Item] = []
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
        clock += hitTakes
        if let cover { return coverAlone ? [cover] : [cover, windows[0]] }
        func find(_ item: Item) -> [Item]? {
            guard item.node.frame.contains(point) else { return nil }
            return (item.children.lazy.compactMap(find).first ?? []) + [item]
        }
        return windows.lazy.compactMap(find).first ?? []
    }
    func takesPress(_ element: Item) -> Bool { pressable }
    func selection(of table: Item) -> [Item]? { meanwhile(); return selected }
    func pictured() async -> Bool { pictures += 1; meanwhile(); before = elsewhere; last = nil; return picture }
    func written(_ query: String) async -> [Written]? { looks += 1; clock += 0.4; reading(); return written }
    func shows(_ box: CGRect) -> Bool { drawn }
    var cursorMoved = false
    func checkFront(cellValue: Bool) throws {
        if cellValue && cursorMoved { throw PressDecline.changed }
        if !front { throw WentAway() }
    }
    func show(at point: CGPoint) { pointed.append(point) }
    func press(_ element: Item) -> PressAnswer { presses += 1; pressed.append(element); works(); return answer }
    func select(_ row: Item, in table: Item) -> PressAnswer { selections += 1; works(); return answer }
    func state(of element: Item, _ query: String) -> [NamedNode] { [element.node] + windows[0].children.map(\.node) }
    func pictureChanged(at point: CGPoint) async -> Bool {
        clock += pictureTime
        return pictureChanges
    }
    func title() -> String? { heading }
    func look(outside box: CGRect) async -> (outside: Bool, still: Bool) {
        defer { last = drawing }
        return (elsewhere != before, last == drawing)
    }
    func pause(_ seconds: Double) async throws {
        clock += seconds
        let due = later.filter { $0.at <= clock }
        later.removeAll { $0.at <= clock }
        due.forEach { $0.does() }
    }
    func draw() { elsewhere += 1; drawing += 1 }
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

    func testFixedChecksKeepPictureDecline() async throws {
        let world = World([Item("AXGenericElement", ["Rose"], presses: true),
                           Item("AXGenericElement", ["Lily"], in: at(10, 50), presses: true)])
        world.followsRows = false
        world.picture = false
        try await declines(.noPicture, world)
    }

    func testFixedChecksNeverFollowMovedRow() async throws {
        let item = Item("AXGenericElement", ["Rose"], presses: true)
        let world = World([item, Item("AXGenericElement", ["Lily"], in: at(10, 50), presses: true)])
        world.followsRows = false
        world.meanwhile = { item.node.frame.origin.y = 100 }
        try await declines(.changed, world)
    }

    func testClippedTitleIsNotALiveRow() {
        let world = World([Item("AXGenericElement", ["Rose"], in: at(-10, 10), presses: true),
                           Item("AXGenericElement", ["Lily"], in: at(-10, 50), presses: true)])
        XCTAssertNil(world.read("Rose").tree.liveRow("Rose"))
    }

    func testLiveWideButtonWithCombinedDescriptionAndExactInputLabel() async throws {
        let item = Item("AXButton", ["Rose, Working, 3m", "Rose"], presses: true)
        item.node.inputLabels = ["Rose"]
        let other = Item("AXButton", ["Lily, Idle, 5m", "Lily"], in: at(10, 50), presses: true)
        other.node.inputLabels = ["Lily"]
        let world = World([Item("AXGroup", in: at(10, 10, 200, 200), holds: [item, other])])
        XCTAssertNotNil(world.read("Rose").tree.liveRow("Rose"))
        world.meanwhile = { item.node.value = "Sample 19" }
        _ = try await press(world)
        XCTAssertEqual(world.presses, 1)
        XCTAssertTrue(world.pressed.first === item)
        other.node.names = ["Rose, Working, 3m", "Rose"]
        other.node.inputLabels = ["Rose"]
        XCTAssertNil(world.read("Rose").tree.liveRow("Rose"))
    }

    func testLiveButtonHasOneExactTitleAmongLongerNames() async throws {
        let item = Item("AXButton", ["Rose"], presses: true)
        let other = Item("AXButton", ["Rose garden"], in: at(10, 50), presses: true)
        let world = World([Item("AXGroup", in: at(10, 10, 200, 200), holds: [item, other])])
        XCTAssertNotNil(world.read("Rose").tree.liveRow("Rose"))
        world.meanwhile = { item.node.value = "Updated" }
        var checks = 0
        _ = try await DirectPress.agentRow("Rose", world: world, refused: NSRegularExpression(pattern: "Pay")) { _ in
            { checks += 1 }
        }
        XCTAssertEqual(checks, 1)
        XCTAssertEqual(world.presses, 1)
        other.node.names = ["Rose"]
        XCTAssertNil(world.read("Rose").tree.liveRow("Rose"))
    }

    func testLiveRowKeepsItsNameWhileStatusAndNeighboursChange() async throws {
        let item = Item("AXGenericElement", ["Rose"], presses: true)
        let other = Item("AXGenericElement", ["Lily"], in: at(10, 50), presses: true)
        let world = World([item, other, Item("AXButton", ["Rose notes"], in: at(200, 80))])
        world.meanwhile = {
            item.node.value = "Reading, 3 minutes"
            other.node.value = "Updated"
        }
        world.pictureChanges = true
        _ = try await press(world)
        XCTAssertEqual(world.presses, 1)
        XCTAssertTrue(world.pressed.first === item)
    }

    func testOnlyTheFirstLabelOfRepeatedNativeRowsSurvivesPreviewChanges() async throws {
        let title = Item("AXStaticText", ["Rose"], in: at(20, 10, 40, 16), presses: true)
        title.node.scrollsByPage = true
        let preview = Item("AXStaticText", ["Watering"], in: at(20, 30, 80, 15), presses: true)
        let row = Item("AXGroup", in: at(10, 10, 180, 40), holds: [title, preview])
        let peer = Item("AXGroup", in: at(10, 50, 180, 40), holds: [Item("AXStaticText", ["Lily"], in: at(20, 50))])
        let world = World([Item("AXGroup", in: at(10, 10, 180, 400), holds: [row, peer])])
        world.meanwhile = { preview.node.names = ["Watered"] }
        XCTAssertNil(world.read("Watering").tree.liveRow("Watering"))
        _ = try await press(world)
        XCTAssertEqual(world.presses, 1)
        preview.node.names = ["Delete album"]
        XCTAssertNil(world.read("Rose").tree.liveRow("Rose"))
    }

    func testLiveRowMustBeUniqueHarmlessAndOutsideWebContent() {
        let item = Item("AXGenericElement", ["Rose"], presses: true)
        let other = Item("AXGenericElement", ["Lily"], in: at(10, 50), presses: true)
        let world = World([item, other])
        func eligible() -> Bool { world.read("Rose").tree.liveRow("Rose") != nil }
        XCTAssertTrue(eligible())
        item.node.value = "Send payment"
        XCTAssertFalse(eligible())
        item.node.value = "Reading"
        XCTAssertNil(world.read("Rose").tree.liveRow("Rose", refused: try! NSRegularExpression(pattern: "Reading")))
        item.node.names = ["Rose", "Rose garden"]
        XCTAssertFalse(eligible())
        item.node.names = ["Rose"]
        other.node.names = ["Rose"]
        XCTAssertFalse(eligible())
        other.node.names = ["Lily"]
        world.windows[0].children = [Item("AXWebArea", holds: [item, other])]
        XCTAssertFalse(eligible())
    }

    func testLiveRowFollowsASwapButNotAReplacementTitleOrRisk() async throws {
        for change in ["swap", "rename", "risk", "duplicate", "disabled", "role", "moving"] {
            let item = Item("AXGenericElement", ["Rose"], presses: true)
            let other = Item("AXGenericElement", ["Lily"], in: at(10, 50), presses: true)
            let world = World([item, other])
            world.meanwhile = {
                switch change {
                case "swap", "moving":
                    swap(&item.node.frame, &other.node.frame)
                    if change == "swap" { world.meanwhile = {} }
                case "rename": item.node.names = ["Rose garden"]
                case "risk": item.node.value = "Delete account"
                case "duplicate": other.node.names = ["Rose"]
                case "disabled": item.node.enabled = false
                default: item.node.role = "AXButton"
                }
            }
            do { _ = try await press(world) } catch let error as VNCTransportError {
                XCTAssertTrue(error.message.contains("nothing was clicked"))
            }
            XCTAssertLessThanOrEqual(world.pictures, 8)
            XCTAssertEqual(world.presses, change == "swap" ? 1 : 0, change)
            if change == "swap" { XCTAssertTrue(world.pressed.first === item) }
        }
    }

    func testCursorMovementDoesNotPreventAnOrdinaryButtonPress() async throws {
        let world = World([rose()])
        world.cursorMoved = true
        world.pictureChanges = true
        let outcome = try await DirectPress.run("Rose", rows: true, alone: true, in: world)
        XCTAssertEqual(outcome, .pressed(remark: nil, sounded: nil))
        XCTAssertEqual(world.presses, 1)
    }

    func testValueOnlyRowStillRequiresAHitAndRechecksBeforeSelecting() async throws {
        let cell = Item("AXCell")
        cell.node.value = "Glade"
        let row = Item("AXRow", holds: [cell])
        let world = World([Item("AXTable", holds: [row])])
        func attempt() async throws -> PressOutcome {
            try await DirectPress.run("Glade", rows: true, alone: true, in: world)
        }
        world.cover = Item("AXButton")
        let covered = try await attempt()
        XCTAssertEqual(covered, .mouse(.covered))
        world.cover = nil
        world.prompt = .dialog
        let blocked = try await attempt()
        XCTAssertEqual(blocked, .mouse(.dialog))
        world.prompt = nil
        world.meanwhile = { cell.node.value = "Ridge" }
        let changed = try await attempt()
        XCTAssertEqual(changed, .mouse(.changed))
        XCTAssertEqual(world.selections, 0)
        world.meanwhile = {}
        cell.node.value = "Glade"
        world.cursorMoved = true
        let moved = try await attempt()
        XCTAssertEqual(moved, .mouse(.changed))
        XCTAssertEqual(world.selections, 0)
        world.cursorMoved = false
        world.works = { world.selected = [row] }
        let selected = try await attempt()
        XCTAssertEqual(selected, .pressed(remark: nil, sounded: nil))
        XCTAssertEqual(world.selections, 1)
        XCTAssertEqual(world.looks, 0)
    }

    func testProofPollCountsTimeSpentTakingThePicture() async throws {
        let world = World([rose()])
        world.pictureTime = 0.03
        world.later = [(0.045, { world.pictureChanges = true })]
        let outcome = try await press(world)
        XCTAssertEqual(outcome, .pressed(remark: nil, sounded: nil))
        XCTAssertEqual(world.presses, 1)
        XCTAssertEqual(world.clock, 0.08, accuracy: 0.001)
    }

    // MARK: By sound

    private func bySound(_ world: World, _ query: String = "rows", groups: Bool = true, lap: (String, Int) -> Void = { _, _ in })
        async throws -> PressOutcome
    {
        try await DirectPress.run(query, rows: true, alone: true, sound: .init(groups: groups), in: world, lap: lap)
    }

    /// Nothing is pressed or shown, and the mouse way looks as it does for a name that is not there.
    private func leaves(_ world: World, _ query: String = "rows", groups: Bool = true, line: UInt = #line) async throws {
        let outcome = try await bySound(world, query, groups: groups)
        XCTAssertEqual(outcome, .mouse(.noName), line: line)
        XCTAssertEqual(world.presses + world.selections, 0, line: line)
        XCTAssertTrue(world.pointed.isEmpty, line: line)
    }

    func testTheOneControlThatSoundsLikeItIsPressedByItsOwnName() async throws {
        let button = rose()
        let world = World([button, Item("AXButton", ["Lily"], in: at(100, 10))])
        world.works = { button.node.value = "on" }
        do { let r = try await bySound(world); XCTAssertEqual(r, .pressed(remark: nil, sounded: "Rose")) }
        XCTAssertTrue(world.presses == 1 && world.pressed[0] === button)
        XCTAssertEqual(world.looks, 1)
        // A row is selected, as for its name.
        let list = World([sidebar([row(10, ["Rose", "See you"]), row(50, ["Lily"])])])
        list.works = { list.selected = [list.windows[0].children[0].children[0].children[0]] }
        do { let r = try await bySound(list); XCTAssertEqual(r, .pressed(remark: nil, sounded: "Rose")) }
        XCTAssertEqual(list.selections, 1)
        // Nothing shows that it worked: said, and not pressed again.
        let still = World([rose()])
        do { let r = try await bySound(still); XCTAssertEqual(r, .pressed(remark: VNCBatchReport.nothingChanged, sounded: "Rose")) }
        XCTAssertEqual(still.presses, 1)
    }

    func testOnlyAskedForAndOnlyWithNothingOfThatName() async throws {
        do { let world = World([rose()]); try await declines(.noName, world, "rows"); XCTAssertEqual(world.looks, 0) }
        // The very name wins, and the screen's text is not read for it.
        let both = World([rose(), Item("AXButton", ["Rows"], in: at(100, 10))])
        both.pictureChanges = true
        do { let r = try await bySound(both); XCTAssertEqual(r, .pressed(remark: nil)) }
        XCTAssertTrue(both.pressed[0].node.names == ["Rows"] && both.looks == 0)
        do {
            let r = try await bySound(World([rose(), Item("AXButton", ["Rows"], in: at(100, 10), enabled: false)]))
            XCTAssertEqual(r, .turnedOff)
        }
        // In part, in its help, or turned off, something has the words.
        for other in [Item("AXButton", ["Rows and Columns"], in: at(100, 10)), Item("AXButton", ["Table"], help: "Rows", in: at(100, 10)),
                      Item("AXButton", ["All Rows"], in: at(100, 10), enabled: false)] {
            try await leaves(World([rose(), other]))
        }
    }

    func testWordsOnTheScreenBeatWhatSoundsLikeThem() async throws {
        for written in [[Written(box: at(300, 300), alone: true)], nil] {
            let world = World([rose()])
            world.written = written
            try await leaves(world)
            XCTAssertEqual(world.looks, 1)
        }
        // Nor is the screen read when nothing sounds like it.
        let world = World([Item("AXButton", ["Lily"])])
        try await leaves(world)
        XCTAssertEqual(world.looks, 0)
    }

    func testASoundIsNoReasonToSkipAnyCheck() async throws {
        let twins = [rose(), Item("AXButton", ["Rose"], in: at(100, 10))]
        try await leaves(World(twins))
        // Two that sound alike, one that is turned off, risky, a message's group, or longer than what was heard.
        try await leaves(World([rose(), Item("AXButton", ["Roze"], in: at(100, 10))]))
        try await leaves(World([Item("AXButton", ["Rose"], enabled: false)]))
        try await leaves(World([Item("AXButton", ["Send"])]), "sent")
        try await leaves(World([Item("AXButton", ["Rose"], help: "Deletes it: delete")]))
        try await leaves(World([Item("AXGroup", ["Rose"], presses: true)]), groups: false)
        try await leaves(World([Item("AXButton", ["Dan"])]), "Dana")
        try await leaves(World([Item("AXWebArea", in: at(0, 0, 600, 500), holds: [rose()])]))
        // In a window behind, or under a sheet.
        try await leaves(World([], others: [Item("AXWindow", in: at(0, 0, 600, 500), holds: [rose()])]))
        try await leaves(World([rose(), Item("AXSheet", in: at(200, 100, 300, 200))]))
        for change: (World) -> Void in [{ $0.limit = 2 }, { $0.cover = Item("AXWindow") }, { $0.drawn = false }, { $0.picture = false },
                                        { $0.pressable = false }, { $0.answer = .notSent }] {
            let world = World([rose(), Item("AXButton", ["Lily"], in: at(100, 10))])
            change(world)
            let outcome = try await bySound(world)
            if world.limit == 2 { XCTAssertEqual(outcome, .mouse(.cutShort)) } else { XCTAssertEqual(outcome, .mouse(.noName)) }
            XCTAssertEqual(world.presses, world.answer == .notSent ? 1 : 0)
        }
    }

    func testWhatChangesWhileTheScreenIsReadStopsAPressBySound() async throws {
        for change: (World) -> Void in [
            { $0.number += 1 }, { $0.windows[0].children = [] }, { $0.windows[0].children[0].node.enabled = false },
            { $0.windows[0].children.append(Item("AXButton", ["Rows"], in: CGRect(x: 100, y: 10, width: 80, height: 30))) },
            { $0.windows[0].children.append(Item("AXButton", ["Rose"], in: CGRect(x: 100, y: 10, width: 80, height: 30))) },
        ] {
            let world = World([rose()])
            world.reading = { change(world) }
            try await leaves(world)
        }
        // And while the picture is taken, as for a name.
        let world = World([rose()])
        world.meanwhile = { world.windows[0].children[0].node.names = ["Lily"] }
        try await leaves(world)
        // Another app in front ends the request.
        let gone = World([rose()])
        gone.reading = { gone.front = false }
        do { _ = try await bySound(gone); XCTFail("pressed") } catch is WentAway {}
        XCTAssertEqual(gone.presses, 0)
    }

    func testTheTraceOfAPressBySoundHasNoName() async throws {
        var trace = PressTrace()
        let world = World([rose()])
        world.cover = Item("AXWindow")
        _ = try await bySound(world, lap: { trace.add($0, $1) })
        let line = trace.line(mouse: .noName)
        XCTAssertTrue(line.contains("screen text 400 ms") && line.contains("something else is at its middle"), line)
        XCTAssertFalse(line.lowercased().contains("rose") || line.contains("rows"), line)
    }

    // MARK: By the words it shows

    private static let sentence = "Update to build 412, which is ready"
    private func tile(_ name: String = sentence, enabled: Bool = true) -> Item { Item("AXButton", [name], in: at(10, 10, 200, 60), enabled: enabled) }
    private func shows(_ world: World, _ box: CGRect? = nil, alone: Bool = true) -> World {
        world.written = [Written(box: box ?? at(20, 20, 60, 20), alone: alone)]
        return world
    }
    private func byWords(_ world: World, alone: Bool = true) async throws -> PressOutcome {
        try await DirectPress.run("update", rows: true, alone: alone, in: world)
    }
    private func isLeft(_ world: World, line: UInt = #line) async throws {
        do { let r = try await byWords(world); XCTAssertEqual(r, .mouse(.noName), line: line) }
        XCTAssertTrue(world.presses + world.selections == 0 && world.pointed.isEmpty, line: line)
    }

    func testAControlThatShowsTheWordsAndIsCalledASentenceIsPressed() async throws {
        let button = tile()
        // Another that has the word in its name shows something else.
        let world = shows(World([Item("AXButton", ["Dismiss the update"], in: at(300, 10)), button]))
        world.works = { button.node.names = ["Updating"] }
        do { let r = try await byWords(world); XCTAssertEqual(r, .pressed(remark: nil)) }
        XCTAssertTrue(world.presses == 1 && world.pressed[0] === button && world.looks == 1)
        let still = shows(World([tile()]))
        do { let r = try await byWords(still); XCTAssertEqual(r, .pressed(remark: VNCBatchReport.nothingChanged)) }
        XCTAssertEqual(still.presses, 1)
        // Part of a longer request: as before, and the screen is not read for it here.
        let part = shows(World([tile()]))
        do { let r = try await byWords(part, alone: false); XCTAssertEqual(r, .mouse(.noName)) }
        XCTAssertTrue(part.presses == 0 && part.looks == 0)
    }

    func testTheWordsMustStandThereOnceAndAlone() async throws {
        let world = World([tile()])
        try await isLeft(world)
        world.written = nil
        try await isLeft(world)
        world.written = [Written(box: at(20, 20, 60, 20), alone: true), Written(box: at(300, 300, 60, 20), alone: true)]
        try await isLeft(world)
        try await isLeft(shows(World([tile()]), alone: false))
    }

    func testThePlaceMustBeInThatControlAndInNothingElse() async throws {
        // Elsewhere, half out of it, in a row with a message, in a field, in a group that takes a press.
        try await isLeft(shows(World([tile()]), at(300, 300)))
        try await isLeft(shows(World([tile()]), at(180, 20, 60, 20)))
        try await isLeft(shows(World([tile(), Item("AXRow", in: at(0, 100, 400, 60), holds: [
            Item("AXStaticText", ["Did you see the update"], in: at(20, 110, 200, 20))])]), at(20, 110, 60, 20)))
        try await isLeft(shows(World([Item("AXRow", in: at(0, 0, 400, 100), holds: [tile()])])))
        try await isLeft(shows(World([Item("AXRow", [Self.sentence], in: at(0, 0, 400, 100))])))
        try await isLeft(shows(World([tile(), Item("AXTextField", in: at(15, 15, 100, 30))])))
        try await isLeft(shows(World([Item("AXGroup", ["Card"], in: at(0, 0, 400, 100), presses: true, holds: [tile()])])))
        try await isLeft(shows(World([Item("AXGroup", [Self.sentence], in: at(0, 0, 400, 100), presses: true)])))
        try await isLeft(shows(World([tile(), Item("AXButton", ["Later"], in: at(60, 10, 50, 60))])))
        // One of another name, though it shows the words.
        try await isLeft(shows(World([tile("Get build 412"), Item("AXButton", [Self.sentence], in: at(300, 10))])))
    }

    func testAWholeNameAnywhereOrARiskyWordLeavesItToTheMouse() async throws {
        try await isLeft(shows(World([tile("Update and delete old data")])))
        try await isLeft(shows(World([Item("AXButton", [Self.sentence], help: "Installs it: install", in: at(10, 10, 200, 60))])))
        // Out of sight, but there.
        let world = shows(World([tile(), Item("AXButton", ["Update"], in: at(10, 900))]))
        try await isLeft(world)
        XCTAssertEqual(world.looks, 0)
        try await isLeft(shows(World([tile(enabled: false)])))
        try await isLeft(shows(World([Item("AXWebArea", in: at(0, 0, 600, 500), holds: [tile()])])))
        try await isLeft(shows(World([tile(), Item("AXSheet", in: at(300, 200, 200, 200))])))
        try await isLeft(shows(World([], others: [Item("AXWindow", in: at(0, 0, 600, 500), holds: [tile()])])))
    }

    func testAControlThatShowsTheWordsIsCheckedLikeAnyOther() async throws {
        for change: (World) -> Void in [
            { $0.cover = Item("AXWindow") }, { $0.drawn = false }, { $0.picture = false }, { $0.pressable = false },
            { world in world.reading = { world.number += 1 } },
            { world in world.reading = { world.windows[0].children[0].node.names = ["Update to build 413"] } },
            { world in world.reading = { world.windows[0].children = [Item("AXButton", [Self.sentence], in: CGRect(x: 10, y: 10, width: 200, height: 60))] } },
            { world in world.meanwhile = { world.windows[0].children[0].node.frame.origin.y += 5 } },
        ] {
            let world = shows(World([tile()]))
            change(world)
            try await isLeft(world)
        }
        let short = shows(World([tile(), Item("AXButton")]))
        short.limit = 2
        do { let r = try await byWords(short); XCTAssertEqual(r, .mouse(.cutShort)) }
        // The middle is free and the words are covered.
        let half = shows(World([Item("AXStaticText", ["Hello"], in: at(12, 12, 70, 30)), tile()]))
        try await isLeft(half)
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

    func testTheNextClickByNameIsFoundBehindWhatIsTyped() throws {
        let lily = #"{"action":"click","says":"Lily"}"#
        XCTAssertEqual(PressRules.nextClick(in: try steps(#"[{"action":"type","text":"hi"},\#(lily)]"#)), "Lily")
        XCTAssertNil(PressRules.nextClick(in: try steps(#"[{"action":"key","key":"Return"}]"#)))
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
        for error in [AXError.cannotComplete, .failure, .illegalArgument, .notImplemented, .apiDisabled, .invalidUIElement] {
            XCTAssertEqual(PressAnswer(error), .maybe, "\(error.rawValue)")
        }
        for error in [AXError.actionUnsupported, .attributeUnsupported] {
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
        // An app that answers slowly: a twin that was not looked at in time still counts.
        let slow = behind(at(200, 150))
        slow.hitTakes = 0.1
        try await declines(.several, slow)
        XCTAssertLessThan(slow.clock, DirectPress.coverBudget + 0.11)
    }

    func testNoPictureIsBegunForWhatIsNotPressed() async throws {
        let off = World([Item("AXButton", ["Rose"], enabled: false)]), nothing = World([])
        for world in [off, nothing] {
            _ = try await press(world)
            XCTAssertEqual(world.pictures, 0)
        }
        let button = World([rose()])
        _ = try await press(button)
        XCTAssertEqual(button.pictures, 1)
    }

    func testOnlyWindowsThatTakeNoClickMayComeAndGo() {
        for owner in ["Window Server", "Wrangle Voice", "wrangle-vnc"] {
            XCTAssertTrue(PressRules.passes(owner: owner, ofFrontApp: false), owner)
            XCTAssertFalse(PressRules.passes(owner: owner, ofFrontApp: true), owner)
        }
        for owner in ["", "UserNotificationCenter", "Finder", "SecurityAgent", "Window"] {
            XCTAssertFalse(PressRules.passes(owner: owner, ofFrontApp: false), owner)
        }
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

    func testBehindADialogDrawnInTheWindowNothingIsPressedOrSelected() async throws {
        for subrole in ["AXDialog", "AXSystemDialog"] {
            let dialog = { (inside: [Item]) in Item("AXGroup", subrole: subrole, in: self.at(200, 100, 300, 200), holds: inside) }
            try await declines(.behindSheet, World([rose(), dialog([])]))
            try await declines(.behindSheet, World([sidebar([row(10, ["Rose"])]), dialog([])]))
            let world = World([dialog([Item("AXButton", ["Rose"], in: at(210, 110))])])
            world.pictureChanges = true
            let outcome = try await press(world)
            XCTAssertEqual(outcome, .pressed(remark: nil))
            // The window itself may be one, and one that does not show covers nothing.
            let gone = World([rose(), Item("AXGroup", subrole: subrole, in: at(2000, 100, 300, 200))])
            gone.windows[0].node.subrole = subrole
            gone.pictureChanges = true
            let second = try await press(gone)
            XCTAssertEqual(second, .pressed(remark: nil))
        }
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

    func testToolbarButtonReusedOrCoveredByTheMenuBarWhileChecking() async throws {
        let note = Item("AXButton", ["New Note"])
        let renamed = World([note])
        renamed.meanwhile = { note.node.names = ["Delete"] }
        try await declines(.changed, renamed, "New Note")
        let covered = World([Item("AXButton", ["New Note"])])
        covered.meanwhile = { covered.cover = Item("AXMenuBarItem", ["New Note"]) }
        try await declines(.covered, covered, "New Note")
        XCTAssertEqual(renamed.presses + covered.presses, 0)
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
        // Under a cover without a name, or with no picture to tell.
        let covered = World([sidebar([row(10, ["Rose"])])])
        covered.drawn = false
        try await declines(.covered, covered)
        covered.picture = false
        try await declines(.noPicture, covered)
    }

    // MARK: Several clicks

    /// Presses each name in turn, as a request does.
    private func chain(_ names: [String], in world: World) async throws -> [PressOutcome] {
        var outcomes: [PressOutcome] = []
        for (index, name) in names.enumerated() {
            let next = index + 1 < names.count ? names[index + 1] : nil
            outcomes.append(try await DirectPress.run(name, rows: false, next: next, in: world))
        }
        return outcomes
    }

    func testTheSaveBehindASlowSheetIsNotPressedTwice() async throws {
        let toolbar = Item("AXButton", ["Save"]), world = World([toolbar])
        world.pictureChanges = true
        world.works = {
            // The button's own highlight at once, and the sheet long after.
            world.drawing += 1
            world.later = [(0.8, {
                world.windows[0].children.append(Item("AXSheet", in: self.at(200, 100, 300, 200),
                                                      holds: [Item("AXButton", ["Save"], in: self.at(210, 110))]))
                world.draw()
            })]
        }
        let outcomes = try await chain(["Save", "save"], in: world)
        // Two of them now: the mouse takes the new one, by the picture from before the press.
        XCTAssertEqual(outcomes, [.pressed(remark: nil), .mouse(.several)])
        XCTAssertEqual(world.presses, 1)
        XCTAssertGreaterThanOrEqual(world.clock, VNCSays.staleSeconds)
    }

    func testAPaneThatLoadsInTwoPhasesIsWaitedFor() async throws {
        let old = Item("AXButton", ["Close"], in: at(300, 100)), new = Item("AXButton", ["Close"], in: at(300, 100))
        let rose = rose(), world = World([rose, old])
        world.pictureChanges = true
        world.works = {
            guard world.presses == 1 else { return }
            world.later = [(0.1, { world.draw() }), (0.3, { world.windows[0].children[1] = new; world.draw() })]
        }
        let outcomes = try await chain(["Rose", "Close"], in: world)
        XCTAssertEqual(outcomes, [.pressed(remark: nil), .pressed(remark: nil)])
        XCTAssertTrue(world.pressed[1] === new)
        XCTAssertEqual(world.clock, 0.3 + PressSettling.quiet, accuracy: 0.11)
    }

    func testAChainWhoseEffectShowsAtOnceIsQuick() async throws {
        let keys = ["5", "+", "3", "="], world = World(keys.enumerated().map { Item("AXButton", [$1], in: at(10, 10 + 50 * Double($0))) })
        world.pictureChanges = true
        world.works = { world.draw() }
        let outcomes = try await chain(keys, in: world)
        XCTAssertEqual(outcomes, Array(repeating: .pressed(remark: nil), count: 4))
        XCTAssertEqual(world.pressed.map { $0.node.names[0] }, keys)
        XCTAssertLessThan(world.clock, 3 * (PressSettling.quiet + 0.11))
    }

    func testTheSameNameTwiceWaitsTheWholeTime() async throws {
        let world = World([Item("AXButton", ["Next"])])
        world.pictureChanges = true
        world.works = { world.draw() }
        let outcomes = try await chain(["Next", "next…"], in: world)
        XCTAssertEqual(outcomes, [.pressed(remark: nil), .pressed(remark: nil)])
        XCTAssertEqual(world.presses, 2)
        XCTAssertEqual(world.clock, VNCSays.staleSeconds, accuracy: 0.06)
    }

    func testOnlyAnEffectOutsideTheControlEndsTheWait() async throws {
        func waits(_ works: @escaping (World) -> Void) async throws -> Double {
            let world = World([rose()])
            world.pictureChanges = true
            world.works = { works(world) }
            _ = try await DirectPress.run("Rose", rows: false, next: "Lily", in: world)
            return world.clock
        }
        let whole = VNCSays.staleSeconds
        for (works, longest) in [({ $0.drawing += 1 }, 1.06), ({ $0.draw() }, 0.36), ({ $0.number = 2 }, 0.36),
                                 ({ $0.heading = "Lily" }, 0.36)] as [((World) -> Void, Double)] {
            let time = try await waits(works)
            XCTAssertLessThan(time, longest)
            XCTAssertGreaterThanOrEqual(time, longest > whole ? whole : PressSettling.quiet)
        }
        // A film in the window never is still.
        let film = try await waits { world in
            world.draw()
            world.later = (1...30).map { (Double($0) * 0.05, { world.draw() }) }
        }
        XCTAssertGreaterThanOrEqual(film, whole)
    }

    func testAPictureThatTookLongDoesNotCountAsQuiet() {
        var settling = PressSettling(pressed: 0, sameName: false)
        XCTAssertFalse(settling.isOver(effect: true, still: false, from: 0, to: 0.4))
        XCTAssertFalse(settling.isOver(effect: true, still: true, from: 0.45, to: 0.9))
        XCTAssertTrue(settling.isOver(effect: true, still: true, from: 0.7, to: 0.95))
    }

    // MARK: The trace

    func testTheTraceSaysTheWayAndTheTimesAndNoName() async throws {
        var trace = PressTrace()
        let world = World([rose()])
        _ = try await DirectPress.run("Rose", rows: true, in: world, lap: { trace.add($0, $1) })
        XCTAssertEqual(trace.line(mouse: nil),
                       "way: press, look 0 ms, read 0 ms, check 0 ms, picture 0 ms, check again 0 ms, press 0 ms, proof 1000 ms")
        XCTAssertEqual(PressTrace().line(mouse: .several), "way: mouse (more than one thing has that name)")
    }
}
