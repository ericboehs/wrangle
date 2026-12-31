import CoreGraphics
import XCTest

@testable import VNCCore

final class NamedElementTests: XCTestCase {
    func testRiskyWebPhrasesMustBeSaidInFull() {
        for strict in [true, false] {
            for phrase in ["Move to bin", "Empty bin", "Force push", "Force-push", "Revoke", "Terminate", "Donate", "Block user",
                           "Block sender", "Block contact", "Block caller", "Block this", "Block and report", "Book now",
                           "Reserve now", "Place bid", "Start trial", "Start free trial", "Roll back", "Clear history", "Clear data",
                           "Wipe", "Make public", "Make private", "Transfer ownership"] {
                XCTAssertNotNil(NamedTree.unsaid("settings", in: [phrase], strict: strict), phrase)
                XCTAssertNil(NamedTree.unsaid(phrase, in: [phrase], strict: strict), phrase)
            }
            XCTAssertNotNil(NamedTree.unsaid("clear", in: ["Clear history"], strict: strict))
            XCTAssertNil(NamedTree.unsaid("settings", in: ["Blocked users", "Block", "Block quote", "Book", "Terms",
                                                           "Trial balance", "Bin locations"], strict: strict))
        }
    }

    private let display = CGRect(x: 0, y: 0, width: 1000, height: 800)

    /// A tree as an app gives it.
    private final class Item {
        let node: NamedNode
        let children: [Item]
        init(_ role: String, _ names: [String] = [], value: String = "", help: String = "", subrole: String = "",
             in frame: CGRect = CGRect(x: 10, y: 10, width: 80, height: 60), hidden: Bool = false, enabled: Bool = true,
             presses: Bool = false, holds children: [Item] = []) {
            node = NamedNode(role: role, subrole: subrole, names: names, value: value, help: help, frame: frame,
                             hidden: hidden, enabled: enabled, presses: presses)
            self.children = children
        }
        init(_ node: NamedNode, _ children: [Item]) {
            self.node = node
            self.children = children
        }
    }

    private func at(_ x: Double, _ y: Double, _ w: Double = 80, _ h: Double = 30) -> CGRect {
        CGRect(x: x, y: y, width: w, height: h)
    }

    private func tree(_ children: [Item], limit: Int = 1000, expired: () -> Bool = { false }) -> NamedTree {
        let window = Item("AXWindow", ["Botsun"], in: CGRect(x: 0, y: 0, width: 600, height: 500), holds: children)
        return NamedTree.walk([window], display: display, limit: limit, expired: expired,
                              read: { ($0.node, $0.children) }).tree
    }

    private func name(_ choice: NamedTree.Choice, in tree: NamedTree) -> String? {
        if case .found(let index) = choice { return tree.nodes[index].names.first ?? tree.nodes[index].help }
        return nil
    }

    func testGoodOnlyNamesAnExactRow() throws {
        let click = try XCTUnwrap(MisheardClick("Good Meadow", clicks: "Meadow"))
        let row = Item("AXRow", ["Meadow"])
        XCTAssertEqual(try tree([Item("AXTable", holds: [row])]).plain(click, groups: true).get(), 2)
        XCTAssertThrowsError(try tree([Item("AXButton", ["Meadow"])]).plain(click, groups: true).get())
        XCTAssertThrowsError(try tree([Item("AXTable", holds: [row, row])]).plain(click, groups: true).get())
    }

    func testNumberNames() {
        let digit = Item("AXButton", ["1 new note"]), word = Item("AXButton", ["One new note"])
        XCTAssertEqual(tree([digit]).choose("one new note", strict: false), .found(1))
        XCTAssertEqual(tree([digit, word]).choose("one new note", strict: false), .found(2))
        XCTAssertEqual(tree([digit, digit]).choose("one new note", strict: false), .several([1, 2]))
        XCTAssertEqual(tree([word]).choose("1 new note", strict: false), .found(1))
        let risky = Item("AXButton", ["Delete 105 files"])
        guard case .refused = tree([risky]).choose("a hundred and five", strict: false) else {
            return XCTFail("A folded number must not supply an unsaid action")
        }
        XCTAssertNil(NamedTree.match("one", "10"))
        XCTAssertNil(NamedTree.match("to", "2"))
    }

    func testLiveTitleIgnoresItsLiveStatusValue() {
        var button = NamedNode(role: "AXButton", names: ["Rose", "Working"], value: "Working", presses: true)
        button.valueIsName = true
        XCTAssertTrue(button.liveTitle("Rose", refused: nil))
        button.names = ["Rose", "Rose garden", "Rose garden"]
        XCTAssertFalse(button.liveTitle("Rose", refused: nil))
    }

    func testLiveWideButtonUsesItsExactInputLabel() {
        var wide = NamedNode(role: "AXButton", names: ["Rose, Working, 3m", "Rose"], presses: true)
        wide.inputLabels = ["Rose"]
        XCTAssertTrue(wide.liveTitle("Rose", refused: nil))
        wide.inputLabels = ["Rose garden"]
        XCTAssertFalse(wide.liveTitle("Rose", refused: nil))
    }

    func testNamedButtonAsksWhetherItTakesAPress() {
        let button = NamedNode(role: "AXButton", names: ["Rose"])
        XCTAssertTrue(NamedTree.mayPress("Rose", button))
        XCTAssertFalse(NamedTree.mayPress("Rose", NamedNode(role: "AXButton", names: ["Lily"])))
        XCTAssertFalse(NamedTree.mayPress("Rose", NamedNode(role: "AXLink", names: ["Rose"])))
    }

    func testOtherWindowsNeedWholeVisibleControlNames() {
        let rose = Item("AXButton", ["Rose"])
        let page = tree([rose, Item("AXHeading", ["Rose"]), Item("AXButton", ["Rose Garden"])])
        XCTAssertEqual(page.visibleControls("Rose", sound: false), [1])
        XCTAssertTrue(page.visibleControls("Garden", sound: false).isEmpty)
        XCTAssertTrue(tree([Item("AXHeading", ["Rose"])]).visibleControls("Rose", sound: true).isEmpty)
        XCTAssertEqual(tree([rose]).visibleControls("rows", sound: true), [1])
        XCTAssertEqual(tree([rose, rose]).visibleControls("Rose", sound: false).count, 2)
        XCTAssertTrue(tree([rose, rose], limit: 2).visibleControls("Rose", sound: true).isEmpty)
    }

    func testAnIconButtonIsFoundByWordsOfItsDescription() {
        let tree = tree([Item("AXButton", ["Build 412 is in TestFlight · Update"]), Item("AXButton", ["Settings"], in: at(10, 90))])
        XCTAssertEqual(name(tree.choose("update", strict: false), in: tree), "Build 412 is in TestFlight · Update")
        XCTAssertEqual(tree.choose("upda", strict: false), .none(nil))
    }

    /// A picture does not tell an agent what a profile picture or an icon is called.
    func testButtonsThatShowNoWordsAreListedByName() {
        func titled(_ item: Item) -> Item {
            var node = item.node
            node.titled = true
            return Item(node, item.children)
        }
        let tree = tree([
            Item("AXButton", ["Open user navigation menu"], in: at(560, 60, 32, 32)),
            Item("AXPopUpButton", ["Create new\n…"], in: at(500, 60, 32, 32)),
            // Its name as shown is not its name, so no click would find it.
            Item("AXButton", ["Pin\u{202E} this"], in: at(440, 60, 32, 32)),
            titled(Item("AXButton", ["Eric Boehs"], in: at(500, 200, 32, 32))),
            // Drawn, by its title or as text inside.
            titled(Item("AXButton", ["Save"], in: at(10, 100))),
            Item("AXLink", ["Pull requests"], in: at(10, 140), holds: [Item("AXStaticText", ["Pull requests"], in: at(10, 140))]),
            // Not to be clicked by an agent, or nobody's to read.
            Item("AXButton", ["Close"], subrole: "AXCloseButton"), Item("AXButton", ["Off"], enabled: false),
            Item("AXTextField", ["Search"]), Item("AXRow", ["A message"]), Item("AXButton"),
            Item("AXButton", [String(repeating: "x", count: 61)]), Item("AXButton", ["Far below"], in: at(10, 900)),
        ])
        XCTAssertEqual(tree.wordless().map(\.name), ["Create new …", "Open user navigation menu", "Eric Boehs"])
        XCTAssertEqual(NamedTree.wordlessLine(Array(tree.wordless().dropFirst().prefix(1))), #"icons [["Open user navigation menu",576,76]]"#)
        XCTAssertNil(NamedTree.wordlessLine([]))
        // One letter with thousands of marks nobody sees, and text that only a screen reader gets.
        let marks = self.tree([Item("AXButton", ["a" + String(repeating: "\u{FE0F}", count: 10_000)]),
                               Item("AXButton", ["Bell"], in: at(10, 90), holds: [Item("AXStaticText", ["Bell"], in: at(10, 90, 1, 1))])])
        XCTAssertEqual(marks.wordless().map(\.name), ["Bell"])
        let many = self.tree((0..<60).map { Item("AXButton", ["Icon \($0)"], in: at(10, Double($0) * 8, 8, 8)) })
        XCTAssertEqual(many.wordless().count, NamedTree.mostWordless)
        // And one is clicked by the name it was listed with.
        XCTAssertEqual(name(tree.choose("Open user navigation menu", strict: true), in: tree), "Open user navigation menu")
    }

    func testOneOfTheSameNameIsCountedFromTheTopThenTheLeft() {
        let tree = tree([Item("AXButton", ["More"], in: at(10, 300)), Item("AXButton", ["More"], in: at(300, 100)),
                         Item("AXButton", ["More"], in: at(10, 100))])
        guard case .several(let found) = tree.choose("More", strict: true) else { return XCTFail() }
        XCTAssertEqual(tree.inOrder(found).map { tree.nodes[$0].frame.origin }, [CGPoint(x: 10, y: 100), CGPoint(x: 300, y: 100), CGPoint(x: 10, y: 300)])
    }

    /// Whatever number the list gives is the one that a click by it finds.
    func testTheListAndTheNumberCountTheSame() {
        let tree = tree([Item("AXButton", ["More"], in: at(300, 101, 20, 20)), Item("AXButton", ["More"], in: at(10, 102, 20, 20)),
                         Item("AXButton", ["More"], in: at(200, 100, 20, 20)), Item("AXButton", ["Share"], in: at(10, 200, 20, 20)),
                         // By its help only: a click on "Share" finds the other.
                         Item("AXButton", help: "Share", in: at(60, 200, 20, 20)), Item("AXButton", help: "Pin", in: at(90, 200, 20, 20))])
        let list = tree.wordless()
        XCTAssertEqual(list.map(\.name), ["More", "More", "More", "Share", "Pin"])
        XCTAssertEqual(list.map(\.number), [1, 2, 3, nil, nil])
        XCTAssertEqual(list.prefix(3).map(\.box.minX), [10, 200, 300])
        XCTAssertEqual(NamedTree.wordlessLine(Array(list.prefix(1))), #"icons [["More",20,112,1]]"#)
    }

    /// A number is only given when a click is sure to count the same.
    func testNoNumberWhereAClickMayCountOtherwise() {
        let two = [Item("AXButton", ["More"], in: at(10, 100, 20, 20)), Item("AXButton", ["More"], in: at(40, 100, 20, 20))]
        XCTAssertEqual(tree(two).wordless().map(\.number), [1, 2])
        for other in [Item("AXGroup", ["More"], in: at(10, 200)), Item("AXStaticText", ["More below"], in: at(10, 200)),
                      Item("AXGroup", help: "More", in: at(10, 200)), Item("AXButton", ["x"], help: String(repeating: "y ", count: 200) + "More", in: at(10, 200))] {
            let numbers = tree(two + [other]).wordless().filter { $0.name == "More" }.map(\.number)
            XCTAssertEqual(numbers, [nil, nil], other.node.role)
        }
        XCTAssertEqual(tree(two + [Item("AXButton", ["Late"], in: at(10, 300, 20, 20))], limit: 3).wordless().map(\.number), [nil, nil])
    }

    /// A table on a web page gives its cells by row and again by column.
    func testATableIsNotCountedTwice() {
        let button = Item("AXButton", ["Edit"], in: at(10, 10, 20, 20))
        let cell = Item("AXCell", in: at(10, 10), holds: [button])
        let table = Item("AXTable", holds: [Item("AXRow", in: at(10, 10), holds: [cell]), Item("AXColumn", in: at(10, 10), holds: [cell])])
        let tree = tree([table])
        XCTAssertEqual(tree.wordless(), [NamedTree.Wordless(name: "Edit", box: button.node.frame, number: nil)])
        guard case .found(let index) = tree.choose("Edit", strict: true) else { return XCTFail() }
        XCTAssertTrue(tree.alone(index, at: CGPoint(x: 20, y: 20)))
        // Its row is out of sight, so it was read by its column alone: a sticky header, or a cell over several rows.
        let sticky = Item("AXCell", in: at(100, 10), holds: [Item("AXButton", ["Edit"], in: at(100, 10, 20, 20)), Item("AXButton", ["Select all"], in: at(130, 10, 20, 20))])
        let long = self.tree([Item("AXTable", holds: [
            Item("AXRow", in: at(10, 10), holds: [cell]), Item("AXRow", in: at(10, 5000), holds: [sticky]),
            Item("AXColumn", in: at(10, 10), holds: [cell]), Item("AXColumn", in: at(100, 10), holds: [sticky])])])
        guard case .found = long.choose("Select all", strict: true) else { return XCTFail() }
        guard case .several(let both) = long.choose("Edit", strict: true) else { return XCTFail() }
        XCTAssertEqual(both.count, 2)
        // Columns without rows are all there is.
        XCTAssertEqual(self.tree([Item("AXTable", holds: [Item("AXColumn", holds: [button])])]).wordless().count, 1)
    }

    /// A page as big as a walk reads, with long texts, is no reason to wait.
    func testTheListIsQuickOnABigPage() {
        let long = String(repeating: "very long help ", count: 140)
        let items = (0..<3900).map { Item("AXButton", ["Icon \($0 % 700)"], help: long, in: at(Double($0 % 50) * 8, Double($0 / 50) * 6, 8, 6)) }
        let tree = tree(items, limit: 4000)
        let start = Date()
        XCTAssertEqual(tree.wordless().count, NamedTree.mostWordless)
        XCTAssertLessThan(Date().timeIntervalSince(start), 8) // Unoptimized, on a busy Mac.
        XCTAssertEqual(tree.wordless(expired: { true }), [])
    }

    /// Safari does not say what an SVG under the pointer belongs to: it counts as the button's own only when nothing else is there.
    func testWhatIsUnderADrawing() {
        let spot = CGPoint(x: 26, y: 26)
        let button = Item("AXButton", ["Profile"], in: at(10, 10, 32, 32), holds: [Item("AXImage", ["Eric"], in: at(10, 10, 32, 32))])
        func over(_ items: [Item]) -> Bool {
            let tree = tree([Item("AXWebArea", holds: [Item("AXGroup", holds: [button])] + items)])
            let control = tree.nodes.firstIndex { $0.names == ["Profile"] }!
            return tree.alone(control, at: spot)
        }
        XCTAssertTrue(over([]))
        XCTAssertTrue(over([Item("AXGroup"), Item("AXButton", ["Elsewhere"], in: at(200, 10))]))
        for cover in [Item("AXButton", ["Delete"]), Item("AXImage"), Item("AXStaticText", ["Sure?"]), Item("AXGroup", subrole: "AXApplicationDialog")] {
            XCTAssertFalse(over([cover]), cover.node.role)
        }
        // A row without a size may hold what covers it.
        XCTAssertFalse(over([Item("AXRow", in: at(10, 10, 0, 0), holds: [Item("AXButton", ["Delete account"])])]))
        XCTAssertTrue(over([Item("AXRow", in: at(10, 5000), holds: [Item("AXButton", ["Far"])])]))
        XCTAssertFalse(tree([button, Item("AXButton", ["Late"], in: at(200, 10))], limit: 3).alone(1, at: spot))
    }

    func testAPageThatHasNothingYetIsAwaited() {
        XCTAssertTrue(tree([Item("AXWebArea")]).awaitsPage)
        XCTAssertFalse(tree([Item("AXWebArea", holds: [Item("AXGroup")])]).awaitsPage)
        XCTAssertFalse(tree([Item("AXButton", ["Save"])]).awaitsPage)
    }

    func testASidebarItemThatIsAPlainGroupIsFoundByItsWholeNameOnly() {
        let tree = tree([Item("AXGroup", ["Wrangler"], value: "Working"), Item("AXGroup", ["Uploader Retry"], in: at(10, 90))])
        XCTAssertEqual(name(tree.choose("Wrangler", strict: false), in: tree), "Wrangler")
        XCTAssertEqual(tree.choose("Uploader", strict: false), .none(nil))
    }

    // MARK: By sound

    private func sound(_ query: String, _ items: [Item], limit: Int = 1000) -> String? {
        tree(items, limit: limit).bySound(query).found?.name
    }

    func testANameHeardAsOtherWordsIsFoundBySound() {
        let names = [Item("AXButton", ["Rose"]), Item("AXGroup", ["Botsun Builder"], in: at(10, 90)),
                     Item("AXRow", in: at(10, 130), holds: [Item("AXStaticText", ["Earl"], in: at(12, 132, 40, 10)),
                                                            Item("AXStaticText", ["Nadia"], in: at(12, 144, 40, 10))])]
        XCTAssertEqual(sound("rows", names), "Rose")
        XCTAssertEqual(sound("URL", names), "Earl")
        XCTAssertEqual(sound("box and builder", names), "Botsun Builder")
        // What a row says after its first text may be a message.
        XCTAssertNil(sound("nadya", names))
        XCTAssertNil(sound("photos", names))
        XCTAssertEqual(tree(names).bySound("rows").near, ["Rose"])
    }

    func testNothingIsClickedBySoundWhenItIsNotClear() {
        let rose = Item("AXButton", ["Rose"])
        XCTAssertNil(sound("rows", [rose, Item("AXButton", ["Rose"], in: at(10, 90))]))
        XCTAssertNil(sound("rows", [rose, Item("AXButton", ["Rhos"], in: at(10, 90))]))
        XCTAssertNil(sound("rows", [rose, Item("AXButton", ["Save"], in: at(10, 90))], limit: 2))
        XCTAssertNil(sound("rows", [Item("AXButton", ["Rose"], enabled: false)]))
        XCTAssertNil(sound("rows", [Item("AXButton", ["Rose"], help: "Delete it")]))
        XCTAssertNil(sound("sent", [Item("AXButton", ["Send"])]))
        XCTAssertNil(sound("rows", [Item("AXStaticText", ["Rose"])]))
        XCTAssertNil(sound("rows", [Item("AXTextField", ["Rose"]), Item("AXTextField", ["Rose"], subrole: "AXSecureTextField", in: at(10, 90))]))
        XCTAssertNil(sound("rows", [Item("AXWebArea", in: at(0, 0, 400, 400), holds: [Item("AXGroup", ["Rose"])])]))
    }

    func testNoApprovalAndNoMessageGoesBySound() {
        XCTAssertNil(sound("rows", [Item("AXButton", ["Rose"], help: "Proceed")]))
        XCTAssertNil(sound("rows", [Item("AXButton", ["Rose"], holds: [Item("AXStaticText", ["Try again"])])]))
        // A mail's row: who wrote, and in another cell what about. The table gives the cells again by column.
        func cell(_ text: String, _ x: Double) -> Item { Item("AXCell", in: at(x, 130, 40, 20), holds: [Item("AXStaticText", [text], in: at(x, 132, 40, 10))]) }
        let table = Item("AXTable", in: at(0, 120, 300, 60), holds: [
            Item("AXRow", in: at(0, 130, 200, 20), holds: [cell("Earl", 10), cell("Rose", 60)]),
            Item("AXColumn", in: at(60, 120, 40, 60), holds: [cell("Rose", 60)])])
        XCTAssertEqual(sound("URL", [table]), "Earl")
        XCTAssertNil(sound("rows", [table]))
        XCTAssertEqual(tree([table]).bySound("rows").near, [])
        let bubble = tree([Item("AXGroup", ["Rose"])])
        XCTAssertEqual(bubble.bySound("rows").found?.name, "Rose")
        XCTAssertNil(bubble.bySound("rows", groups: false).found)
        XCTAssertEqual(bubble.bySound("rows", groups: false).near, [])
        XCTAssertEqual(tree([Item("AXGroup", ["Rose"], presses: true)]).bySound("rows", groups: false).near, [])
    }

    func testNothingGoesBySoundWhenSomethingMayHaveTheName() {
        for why in [PressDecline.otherWindow, .several, .behindSheet, .kind, .cutShort, .covered, .changed, .risky, .web] {
            XCTAssertFalse(why.leavesSound, why.rawValue)
        }
        for why in [PressDecline.noName, .off, .drawsPages, .unreadable] { XCTAssertTrue(why.leavesSound, why.rawValue) }
    }

    func testOnlyALonePlainClickMayGoBySound() throws {
        let click = #"{"action":"click","says":"rows"}"#
        func may(_ batch: String) throws -> Bool { LocalBatch.mayGoBySound(try LocalBatch.parse(batch)) }
        XCTAssertTrue(try may("[\(click)]"))
        for batch in ["[\(click),\(click)]", "[\(click),{\"action\":\"type\",\"text\":\"a\"}]", #"[{"action":"type","text":"rows"}]"#,
                      #"[{"action":"open","app":"Rows"},{"action":"type","text":"a"}]"#, #"[{"action":"click","says":"rows","number":2}]"#,
                      #"[{"action":"click","says":"rows","button":"right"}]"#, #"[{"action":"click","says":"rows","count":2}]"#,
                      #"[{"action":"key","key":"Return"}]"#] {
            XCTAssertFalse(try may(batch), batch)
        }
    }

    func testHelpIsTheLastThingLookedAt() {
        let helped = Item("AXButton", help: "Reload the page", in: at(10, 90))
        let one = tree([helped])
        XCTAssertEqual(name(one.choose("reload", strict: false), in: one), "Reload the page")
        let two = tree([helped, Item("AXButton", ["Reload"])])
        XCTAssertEqual(name(two.choose("reload", strict: false), in: two), "Reload")
    }

    func testANameOnTwoElementsIsAmbiguous() {
        let tree = tree([Item("AXButton", ["Save"]), Item("AXButton", ["Save"], in: at(200, 10)), Item("AXButton", ["Save All"], in: at(10, 90))])
        XCTAssertEqual(tree.choose("save", strict: false), .several([1, 2]))
    }

    func testAButtonAndTheTextInItAreOneButTwoInARowAreTwo() {
        let text = Item("AXStaticText", ["Update"], in: at(20, 20, 40, 10))
        let button = tree([Item("AXButton", ["Update"], holds: [text])])
        XCTAssertEqual(button.choose("update", strict: false), .found(2))
        let twice = [text, Item("AXStaticText", ["Update"], in: at(20, 40, 40, 10))]
        XCTAssertEqual(name(tree([Item("AXButton", holds: twice)]).choose("update", strict: false), in: button), "Update")
        XCTAssertEqual(tree([Item("AXRow", holds: twice)]).choose("update", strict: false), .several([2, 3]))
        XCTAssertEqual(tree([Item("AXGroup", ["Panel"], presses: true, holds: twice)]).choose("update", strict: false), .several([2, 3]))
    }

    func testHiddenOffscreenAndPasswordFieldsAreLeftOut() {
        let tree = tree([
            Item("AXButton", ["Go"], hidden: true),
            Item("AXGroup", hidden: true, holds: [Item("AXButton", ["Go"])]),
            Item("AXButton", ["Go"], in: at(700, 10)),
            Item("AXButton", ["Go"], in: .zero),
            Item("AXScrollArea", in: at(0, 100, 200, 100), holds: [Item("AXButton", ["Go"], in: at(10, 300))]),
            Item("AXTextField", ["Go"], subrole: "AXSecureTextField"),
        ])
        XCTAssertEqual(tree.choose("go", strict: false), .none(nil))
    }

    func testTheShownPartOfAScrolledElementIsKept() {
        let tree = tree([Item("AXScrollArea", in: at(0, 100, 200, 100), holds: [Item("AXButton", ["Go"], in: at(10, 180, 80, 40))])])
        XCTAssertEqual(tree.nodes[2].shown, at(10, 180, 80, 20))
    }

    func testAFieldsTextIsNoName() {
        let field = Item("AXTextField", ["Search"], value: "")
        XCTAssertEqual(tree([field]).choose("search", strict: false), .found(1))
    }

    func testAnElementTurnedOffIsNotSwappedForAnother() {
        let tree = tree([Item("AXButton", ["Update"], enabled: false), Item("AXButton", ["Update All"], in: at(10, 90))])
        XCTAssertEqual(tree.choose("update", strict: false), .refused("what has that name is turned off"))
    }

    func testATreeCutShortNeverPicks() {
        let items = [Item("AXButton", ["Go"]), Item("AXButton", ["Go"], in: at(200, 10))]
        XCTAssertEqual(tree(items, limit: 2).choose("go", strict: false), .none(NamedTree.unread))
        var reads = 0
        let slow = tree(items, expired: { reads += 1; return reads > 2 })
        XCTAssertFalse(slow.complete)
        XCTAssertEqual(slow.choose("go", strict: true), .none(NamedTree.unread))
        let dumb = NamedTree.walk([1], display: display, limit: 9, expired: { false }, read: { _ in nil }).tree
        XCTAssertFalse(dumb.complete)
    }

    func testAPlainClickStopsAtARiskyWordNobodySaid() {
        let tree = tree([Item("AXButton", ["Delete Wrangler"])])
        XCTAssertEqual(tree.choose("wrangler", strict: false),
                       .refused("what has that in its name also says \"Delete\"; say its whole name"))
        XCTAssertEqual(tree.choose("delete wrangler", strict: false), .found(1))
        // The agent's goes on to be asked about.
        XCTAssertEqual(tree.choose("wrangler", strict: true), .found(1))
    }

    /// Part of a risk is not the risk said: "log" is not "Log Out".
    func testOnlyARiskSaidInFullCountsAsSaid() {
        for (said, name) in [("log", "Log Out"), ("save", "Don’t Save"), ("down", "Shut Down"), ("check", "Check Out"),
                             ("quit", "Force Quit"), ("out", "Sign Out")] {
            let tree = tree([Item("AXButton", [name])])
            guard case .refused = tree.choose(said, strict: false) else { XCTFail(name); continue }
            XCTAssertNotNil(NamedTree.unsaid(said, in: [name], strict: true), name)
            XCTAssertEqual(tree.choose(name, strict: false), .found(1), name)
            XCTAssertEqual(tree.choose(name.lowercased(), strict: false), .found(1), name)
        }
        XCTAssertNotNil(NamedTree.unsaid("log", in: ["Log-out"], strict: true))
        XCTAssertNil(NamedTree.unsaid("don't save", in: ["Don’t Save"], strict: false))
        XCTAssertNil(NamedTree.unsaid("inbox", in: ["Inbox, 3 unread"], strict: false))
    }

    /// Two things of that name, one or both risky: not a reason to let the agent pick one.
    func testARiskAmongSeveralIsRefusedToo() {
        let two = tree([Item("AXButton", ["Archive message"]), Item("AXButton", ["Archive message"], in: at(200, 10))])
        guard case .refused = two.choose("message", strict: false) else { return XCTFail("one is as risky as the other") }
        XCTAssertEqual(two.choose("message", strict: true), .several([1, 2]))
        XCTAssertEqual(two.choose("archive message", strict: false), .several([1, 2]))
        XCTAssertNotNil(two.warning("message"))
        XCTAssertNil(two.warning("archive message"))
        let safe = tree([Item("AXButton", ["New message"]), Item("AXButton", ["New message"], in: at(200, 10))])
        XCTAssertNil(safe.warning("message"))
    }

    func testAnAgentsClickIsJudgedByEverythingTheElementSays() throws {
        let tree = tree([
            Item("AXButton", ["Next"], value: "Pay now", help: "Deletes nothing",
                 holds: [Item("AXStaticText", ["Next"], in: at(20, 20, 20, 10)), Item("AXImage", ["Send"], in: at(700, 20))]),
        ])
        guard case .found(let index) = tree.choose("next", strict: true) else { return XCTFail("not found") }
        XCTAssertEqual(tree.texts(of: index), ["Next", "Pay now", "Deletes nothing", "Next", "Send"])
        let refused = try NSRegularExpression(pattern: #"(?i)\b(?:send|pay)\b"#)
        XCTAssertTrue(FocusGuard.reason("the control there reads", texts: tree.texts(of: index), refused: refused)!
            .hasPrefix("the control there reads \"Pay\", \"Send\" (#"))
        XCTAssertEqual(NamedTree.unsaid("claude", in: ["Allow Claude always"], strict: true), "\"Allow\", \"always\"")
        XCTAssertEqual(NamedTree.unsaid("report", in: ["Open report"], strict: true), "\"Open\"")
        XCTAssertNil(NamedTree.unsaid("report", in: ["Open report"], strict: false))
    }

    func testOneListEntryBeatsAnInertHeadingButNotAnotherEntry() {
        let label = Item("AXStaticText", ["Blue River"], in: at(15, 15, 80, 20))
        let row = Item("AXRow", in: at(10, 10, 200, 40), holds: [label, Item("AXStaticText", ["Running"], in: at(120, 15))])
        let title = Item("AXHeading", ["Blue River"], in: at(250, 20))
        let points = [CGPoint(x: 40, y: 25), CGPoint(x: 270, y: 32)]
        let page = tree([row, title])
        let choice = page.settle("Blue River", among: points)
        XCTAssertEqual(choice.map { page.nodes[$0].role }, "AXStaticText")
        XCTAssertNil(tree([row, title, row]).settle("Blue River", among: points))
    }

    func testSeveralPlacesOnTheScreenAreSettledOnlyWhenAllAreAccountedFor() {
        let button = Item("AXButton", ["Save"])
        let text = Item("AXStaticText", ["Save your work"], in: at(200, 200, 100, 20))
        let onButton = CGPoint(x: 50, y: 40), onText = CGPoint(x: 220, y: 210), elsewhere = CGPoint(x: 400, y: 400)
        XCTAssertEqual(tree([button, text]).settle("save", among: [onButton, onText]), 1)
        XCTAssertNil(tree([button, text]).settle("save", among: [onButton, elsewhere]))
        XCTAssertNil(tree([button, text]).settle("save", among: [onText, elsewhere]))
        XCTAssertNil(tree([button, Item("AXLink", ["Save as draft"], in: at(200, 200, 100, 20))]).settle("save", among: [onButton, onText]))
        XCTAssertNil(tree([button, text], limit: 2).settle("save", among: [onButton, onText]))
    }

    // MARK: In a batch

    /// The number each look by name was given.
    private var numbers: [Int?] = []

    private func run(_ json: String, lines: [OCRLine] = [], find: NamedFind) async throws -> (sent: [VNCBatchPoint], said: [String], asked: Int, unresolved: Bool) {
        var sent: [VNCBatchPoint] = [], said: [String] = [], asked = 0, numbers: [Int?] = []
        let frame = Framebuffer(width: 100, height: 100)
        let outcome = try await VNCBatchRunner.run(
            steps: try VNCBatch.parse(json, asciiOnly: false), baseline: frame, state: nil, lastPointer: nil,
            send: { sent += $1 }, refresh: { frame }, pace: { _ in }, report: { said.append($0) },
            recognize: { _ in lines }, named: { _, number, _ in asked += 1; numbers.append(number); return find })
        self.numbers = numbers
        return (sent, said, asked, outcome.unresolved)
    }

    private func match(_ text: String, _ x: Int) -> VNCSaysMatch {
        VNCSaysMatch(text: text, exact: true, x: x, y: 10, w: 20, h: 10, lineX: x, lineY: 10, lineW: 20, lineH: 10)
    }

    private let click = #"[{"action":"click","says":"Update"}]"#

    func testABatchClicksWhatTheTreeNamesWhenTheScreenDoesNotSayIt() async throws {
        let ran = try await run(click, find: NamedFind(.found(match("Update", 40))))
        XCTAssertEqual(ran.sent, [VNCBatchPoint(x: 50, y: 15)])
    }

    func testABatchStopsOnTwoOfThatNameAndSaysWhyOnNone() async throws {
        let two = try await run(click, find: NamedFind(.ambiguous([match("Update", 0), match("Update", 40)])))
        XCTAssertTrue(two.sent.isEmpty)
        XCTAssertTrue(two.said[0].contains("STOPPED: 2 things have that name"), two.said[0])
        // Listed so that the next click can say which, by the number that then counts the names.
        let listed = try await run(click, find: NamedFind(.ambiguous([match("Update", 0), match("Update", 40)]), numbered: true))
        XCTAssertTrue(listed.said[0].contains("2 things have that name; say which by its number"), listed.said[0])
        XCTAssertTrue(listed.said[2].contains("2. "), listed.said[2])
        let second = #"[{"action":"click","says":"Update","number":2}]"#
        let picked = try await run(second, find: NamedFind(.found(match("Update", 40))))
        XCTAssertEqual(picked.sent, [VNCBatchPoint(x: 50, y: 15)])
        XCTAssertEqual(numbers, [2])
        let none = try await run(click, find: NamedFind(.none, note: "what has that name is turned off"))
        XCTAssertTrue(none.sent.isEmpty)
        XCTAssertTrue(none.said[0].hasSuffix("could not read \"Update\" on the screen; what has that name is turned off"), none.said[0])
    }

    func testTextOnTheScreenIsClickedWithoutLookingAtTheTree() async throws {
        let line = OCRLine(text: "Update", confidence: 1, x: 0, y: 0, w: 20, h: 10)
        let ran = try await run(click, lines: [line], find: NamedFind(.none))
        XCTAssertEqual(ran.asked, 0)
        XCTAssertEqual(ran.sent, [VNCBatchPoint(x: 10, y: 5)])
    }

    // MARK: With numbers, and handing on to the agent

    private func lines(_ xs: Int...) -> [OCRLine] {
        xs.map { OCRLine(text: "Update", confidence: 1, x: $0, y: 0, w: 20, h: 10) }
    }
    private let second = #"[{"action":"click","says":"Update","number":2}]"#

    /// A number counts places on the screen as long as there is one. Only then it counts names, and says which it wants.
    func testANumberIsAnsweredByANameOnlyWhenTheScreenSaysItNowhere() async throws {
        let named = NamedFind(.found(match("Update", 70)))
        let one = try await run(second, lines: lines(0), find: named)
        XCTAssertEqual(one.asked, 0)
        XCTAssertTrue(one.sent.isEmpty)
        XCTAssertTrue(one.unresolved)
        let none = try await run(second, find: named)
        XCTAssertEqual(numbers, [2])
        XCTAssertEqual(none.sent, [VNCBatchPoint(x: 80, y: 15)])
        let ran = try await run(second, lines: lines(0, 40), find: named)
        XCTAssertEqual(ran.sent, [VNCBatchPoint(x: 50, y: 5)])
    }

    func testSeveralPlacesAreSettledByANameOrListedByNumber() async throws {
        let settled = try await run(click, lines: lines(0, 40), find: NamedFind(.found(match("Update", 40))))
        XCTAssertEqual(settled.sent, [VNCBatchPoint(x: 50, y: 15)])
        let places = VNCSays.places(query: "Update", in: lines(0, 40))
        let open = try await run(click, lines: lines(0, 40), find: NamedFind(.ambiguous(places), numbered: true))
        XCTAssertTrue(open.unresolved)
        XCTAssertTrue(open.said[0].contains("2 places on the screen say that, none new; say which by its number"), open.said[0])
        XCTAssertTrue(open.said[1].hasPrefix("  1. "), open.said[1])
        // A dialog looked at alone counts otherwise than the whole picture does.
        let dialog = try await run(click, lines: lines(0, 40), find: NamedFind(.ambiguous(places)))
        XCTAssertTrue(dialog.said[0].contains("say more of the words"), dialog.said[0])
        XCTAssertFalse(dialog.said[1].contains("1. "), dialog.said[1])
    }

    /// Two of one name are not places a number counts, so they get none.
    func testOnlyWhatNothingRefusedGoesOnToTheAgent() async throws {
        let two = try await run(click, find: NamedFind(.ambiguous([match("Update", 0), match("Update", 40)])))
        XCTAssertTrue(two.unresolved)
        XCTAssertFalse(two.said[1].contains("1. "), two.said[1])
        let nowhere = try await run(click, find: NamedFind(.none, note: NamedTree.unread))
        XCTAssertTrue(nowhere.unresolved)
        let refused = try await run(click, find: NamedFind(.none, note: "also says \"Delete\"", refused: true))
        XCTAssertFalse(refused.unresolved)
        XCTAssertTrue(refused.sent.isEmpty)
        // The same when the screen says the words in several places, and a name there has a risky word.
        let places = VNCSays.places(query: "Update", in: lines(0, 40))
        let several = try await run(click, lines: lines(0, 40), find: NamedFind(.ambiguous(places), refused: true, numbered: true))
        XCTAssertFalse(several.unresolved)
        XCTAssertTrue(several.sent.isEmpty)
    }

    /// The words the agent is asked about in the Claude and ChatGPT apps, kept the same in lib/wrangle/agent_ai_apps.rb.
    func testAPlainClickStopsAtAnApprovalNobodySaid() throws {
        for word in NamedTree.approvals.map({ $0.replacingOccurrences(of: "\\s+", with: " ") }) {
            let tree = tree([Item("AXButton", ["\(word) tests"])])
            guard case .refused = tree.choose("tests", strict: false) else { XCTFail(word); continue }
            XCTAssertEqual(tree.choose("\(word) tests", strict: false), .found(1), word)
        }
    }
}
