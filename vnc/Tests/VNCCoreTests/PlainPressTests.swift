import XCTest

@testable import VNCCore

final class PlainPressTests: XCTestCase {
    private struct Item {
        var node: NamedNode
        var children: [Item]
        init(_ role: String, _ names: [String] = [], help: String = "", enabled: Bool = true, presses: Bool = false,
             subrole: String = "", y: Double = 10, holds children: [Item] = []) {
            node = NamedNode(role: role, subrole: subrole, names: names, help: help, frame: CGRect(x: 10, y: y, width: 80, height: 30),
                             enabled: enabled, presses: presses)
            self.children = children
        }
    }

    private func tree(_ items: [Item], limit: Int = 1000) -> NamedTree {
        var window = Item("AXWindow", ["Shelf"], holds: items)
        window.node.frame = CGRect(x: 0, y: 0, width: 600, height: 500)
        return NamedTree.walk([window], display: CGRect(x: 0, y: 0, width: 1000, height: 800), limit: limit, expired: { false },
                              read: { ($0.node, $0.children) }).tree
    }

    private func row(_ texts: [String], y: Double = 10) -> Item {
        Item("AXRow", y: y, holds: [Item("AXCell", y: y, holds: texts.map { Item("AXStaticText", [$0], y: y) })])
    }

    private func list(_ rows: [Item]) -> Item {
        var outline = Item("AXOutline", holds: rows)
        outline.node.frame = CGRect(x: 0, y: 0, width: 200, height: 400)
        return outline
    }

    private func why(_ result: Result<Int, PressDecline>) -> PressDecline? {
        if case .failure(let why) = result { why } else { nil }
    }

    private let bible = Item("AXButton", ["Study Bible"])

    private func collect(_ items: [Item], _ heard: String = "Collect Study Bible", groups: Bool = true) throws -> PressDecline? {
        let name = heard.split(separator: " ").dropFirst().joined(separator: " ")
        return why(tree(items).plain(try XCTUnwrap(MisheardClick(heard, clicks: name)), groups: groups))
    }

    // MARK: The verb

    func testWhatRecognizersWriteForClick() {
        for word in ["Collect", "clique", "Quick", "lick", "flick", "cluck", "clicked", "clicks", "cleric", "klick", "clic", "Click,"] {
            XCTAssertEqual(SoundMatch.soundsLikeClick(word), word != "Click,", word)
        }
    }

    func testOtherVerbsAreMeant() {
        for word in ["select", "open", "close", "check", "quit", "pick", "clear", "clean", "clip", "kick", "lock", "look", "like", "link",
                     "copy", "cut", "call", "cancel", "clock", "block", "press", "type", "hide", "show", "play", "stop", "delete", "send",
                     "read", "find", "connect", "correct", "collapse", "please", "the", "", "a", "5", "click-on"] {
            XCTAssertFalse(SoundMatch.soundsLikeClick(word), word)
        }
    }

    func testOnlyTheVerbMayBeWrong() {
        XCTAssertEqual(MisheardClick("Collect Study Bible.", clicks: "Study Bible")?.heard, "Collect Study Bible")
        XCTAssertNotNil(MisheardClick("collect study bible", clicks: "Study Bible"))
        for (heard, name) in [("Collect Study Bibles", "Study Bible"), ("Collect the Study Bible", "Study Bible"), ("Collect", "Collect"),
                              ("Collect on Rose", "Rose"), ("Select Study Bible", "Study Bible"), ("Study Bible", "Bible"),
                              ("Collect Send", "Send"), ("Quick Delete All", "Delete All"), ("Collect Continue", "Continue"),
                              ("Quick Open", "Open"), ("Quick OK", "OK"), ("Quick Hi", "Hi"),
                              ("Collect one two three four five", "one two three four five")] {
            XCTAssertNil(MisheardClick(heard, clicks: name), heard)
        }
    }

    // MARK: What is there

    func testTheOneControlOfThatNameIsPressed() throws {
        XCTAssertNil(try collect([bible, Item("AXButton", ["Earl"], y: 50)]))
        XCTAssertNil(try collect([list([row(["Study Bible", "See you at ten"]), row(["Earl"], y: 50)])]))
        let found = tree([Item("AXButton", ["Study Bible"])])
        XCTAssertEqual(found.written("study bible", in: 1), "Study Bible")
    }

    func testAnythingLessGoesOnAsItWasHeard() throws {
        XCTAssertEqual(try collect([]), .noName)
        XCTAssertEqual(try collect([Item("AXButton", ["Study Bibles"])]), .noName)
        XCTAssertEqual(try collect([Item("AXButton", ["My Study Bible"])]), .noName)
        XCTAssertEqual(try collect([Item("AXButton", help: "Study Bible")]), .noName)
        // A text is no control, nor is what a row says further on.
        XCTAssertEqual(try collect([Item("AXStaticText", ["Study Bible"])]), .noName)
        XCTAssertEqual(try collect([list([row(["Earl", "Study Bible"])])]), .noName)
        XCTAssertEqual(try collect([bible, Item("AXButton", ["Study Bible"], y: 50)]), .several)
        XCTAssertEqual(try collect([bible, Item("AXStaticText", ["Study Bible"], y: 50)]), .several)
        XCTAssertNotNil(try collect([Item("AXButton", ["Study Bible"], enabled: false)]))
        XCTAssertEqual(try collect([Item("AXWebArea", holds: [bible])]), .web)
        XCTAssertEqual(try collect([bible, Item("AXSheet", y: 100)]), .behindSheet)
        let click = try XCTUnwrap(MisheardClick("Collect Study Bible", clicks: "Study Bible"))
        XCTAssertNotNil(why(tree([bible, Item("AXButton", ["Earl"])], limit: 2).plain(click, groups: true)))
    }

    func testNothingRiskyOrThatApprovesInAllItSays() throws {
        for help in ["Deletes it: delete", "Send", "Allow it", "Opens: open", "Continue"] {
            XCTAssertNotNil(try collect([Item("AXButton", ["Study Bible"], help: help)]), help)
            XCTAssertNotNil(why(tree([Item("AXButton", ["Study Bible"], help: help)]).plain("Study Bible", rows: false)), help)
        }
        XCTAssertNotNil(try collect([list([Item("AXRow", holds: [Item("AXCell", ["Study Bible"], help: "Delete")])])]))
    }

    func testAGroupInAChatMayBeAMessage() throws {
        let group = Item("AXGroup", ["Study Bible"], presses: true)
        XCTAssertNil(try collect([group]))
        XCTAssertEqual(try collect([group], groups: false), .noName)
    }

    func testAllTheWordsInANameMeanThatName() throws {
        let look = Item("AXButton", ["Preview"], y: 50)
        XCTAssertNil(try collect([look], "Quick Preview"))
        for other in [Item("AXButton", ["Quick Preview"], y: 90), Item("AXMenuItem", ["Show Quick Preview"], y: 90),
                      Item("AXButton", ["Eye"], help: "Quick preview", y: 90)] {
            XCTAssertEqual(try collect([look, other], "Quick Preview"), .otherWords)
        }
    }

    // MARK: The agent's

    func testAPressOfTheAgentsIsOnOneWholeControlAndNoRow() {
        func plain(_ items: [Item], _ query: String = "Study Bible") -> PressDecline? { why(tree(items).plain(query, rows: false)) }
        XCTAssertNil(plain([bible]))
        XCTAssertEqual(plain([bible], "Study"), .noName)
        XCTAssertEqual(plain([bible], "Study Bibel"), .noName)
        XCTAssertEqual(plain([bible, Item("AXButton", ["Study Bible"], y: 50)]), .several)
        // The mouse would give the list the keyboard.
        XCTAssertEqual(plain([list([row(["Study Bible"])])]), .keysFollow)
        XCTAssertNotNil(plain([Item("AXTextField", ["Study Bible"])]))
        XCTAssertNotNil(plain([Item("AXGroup", ["Study Bible"], presses: true, holds: [Item("AXTextField")])]))
        XCTAssertNotNil(plain([Item("AXPopUpButton", ["Study Bible"])]))
        XCTAssertNotNil(plain([Item("AXButton", ["Study Bible"], enabled: false)]))
        for name in ["OK", "Continue", "Got it", "Sure", "Send", "Open", "Copy", "Run", "Allow"] {
            XCTAssertNotNil(plain([Item("AXButton", [name])], name), name)
        }
        XCTAssertNotNil(plain([Item("AXButton", ["Study Bible"], holds: [Item("AXStaticText", ["Delete"])])]))
    }

    func testOnlyOneExactNativeToolbarButtonCanBePressedWithoutHover() throws {
        let note = Item("AXButton", ["New Note"], help: "Create a note")
        let bar = Item("AXToolbar", holds: [note])
        XCTAssertEqual(try tree([bar]).toolbarButton("new note").get(), 2)
        for items in [[note], [bar, bar], [bar, list([row(["New Note"])])], [Item("AXWebArea", holds: [bar])],
                      [Item("AXToolbar", holds: [Item("AXButton", ["New Note"], enabled: false)])],
                      [Item("AXToolbar", holds: [Item("AXButton", ["New Note"], help: "Delete note")])]] {
            XCTAssertThrowsError(try tree(items).toolbarButton("New Note").get())
        }
        XCTAssertThrowsError(try tree([bar]).toolbarButton("Note").get())
    }

    func testTheTextReadIsLevelWithTheControlAndWhole() throws {
        let area = try XCTUnwrap(PressRules.surroundings(of: CGRect(x: 50, y: 100, width: 80, height: 30), scale: 2, width: 800, height: 600))
        XCTAssertEqual(area, Framebuffer.Rect(x: 0, y: 152, width: 800, height: 156))
        let top = try XCTUnwrap(PressRules.surroundings(of: CGRect(x: 0, y: 0, width: 80, height: 30), scale: 1, width: 800, height: 40))
        XCTAssertEqual(top, Framebuffer.Rect(x: 0, y: 0, width: 800, height: 40))
        XCTAssertNil(PressRules.surroundings(of: CGRect(x: 0, y: 900, width: 80, height: 30), scale: 1, width: 800, height: 600))
    }

    func testOnlyALonePlainClickHasWordsToPress() throws {
        func words(_ batch: String) throws -> String? { LocalBatch.loneClick(try LocalBatch.parse(batch)) }
        let click = #"{"action":"click","says":"Rose"}"#
        XCTAssertEqual(try words("[\(click)]"), "Rose")
        for batch in ["[\(click),\(click)]", #"[{"action":"click","says":"Rose","button":"right"}]"#, #"[{"action":"click","says":"Rose","count":2}]"#,
                      #"[{"action":"click","says":"Rose","number":2}]"#, #"[{"action":"click","says":"Rose","expect":"Hi"}]"#,
                      #"[{"action":"open","app":"Rose"}]"#, #"[{"action":"key","key":"Return"}]"#] {
            XCTAssertNil(try words(batch), batch)
        }
    }

    func testTheTraceSaysThatNothingWasPressedAndNoName() {
        var trace = PressTrace()
        trace.add("read", 30)
        XCTAssertEqual(trace.line(notPressed: .noName), "way: no press (nothing has that whole name), read 30 ms")
    }
}
