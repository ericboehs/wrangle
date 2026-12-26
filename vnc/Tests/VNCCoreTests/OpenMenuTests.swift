import XCTest

@testable import VNCCore

final class OpenMenuTests: XCTestCase {
    private typealias Node = OpenMenu.Node

    private func item(_ name: String?, enabled: Bool = true) -> Node { Node("AXMenuItem", name: name, enabled: enabled) }
    private let menu = Node("AXMenu")
    private let app = Node("AXApplication")
    private let page = Node("AXWebArea")

    private func answer(_ chain: [Node]?, window: Bool = true, number: Int = 7, lines: [String]? = nil,
                        after: Bool = false, said: [String] = [], finder: Bool = false) -> OpenMenu.Answer {
        let shown = lines ?? (window ? [chain?.first?.name].compactMap { $0 } : [])
        return OpenMenu.answer(chain: chain, window: window ? number : nil, lines: shown, after: after, said: said, finder: finder)
    }
    private func asked(_ answer: OpenMenu.Answer) -> String {
        if case .ask(let reason) = answer { return reason }
        return "\(answer)"
    }
    private func refuses(_ answer: OpenMenu.Answer) -> Bool { if case .refuse = answer { true } else { false } }

    /// The form lib/wrangle/agent_menus.rb reads; its test has the same line.
    func testANativeItemIsNamedInAFixedForm() {
        XCTAssertEqual(asked(answer([item("Close Session"), menu, app], lines: ["Close Session ⌘W"])),
                       "it picks \"Close Session\" in a menu (#\(FocusGuard.tag(["Close Session", "window 7"])))")
        XCTAssertEqual(asked(answer([item("Archive"), menu, item("Move To"), menu, app])),
                       "it picks \"Move To\" > \"Archive\" in a menu (#\(FocusGuard.tag(["Move To", "Archive", "window 7"])))")
        // The menu bar's own title is no submenu.
        XCTAssertTrue(asked(answer([item("Export…"), menu, Node("AXMenuBarItem"), Node("AXMenuBar"), app], after: true))
            .hasPrefix("it picks \"Export…\" in a menu (#"))
        // Without a right click the menu bar's and a pop-up button's go by the other checks, as before.
        XCTAssertEqual(answer([item("Bold"), menu, Node("AXMenuBarItem"), Node("AXMenuBar"), app]), .none)
        XCTAssertEqual(answer([item("Germany"), menu, Node("AXPopUpButton"), Node("AXWindow"), app]), .none)
        // Right after a right click too: the same words, so a yes or a waiver holds.
        XCTAssertEqual(answer([item("Rename"), menu, app]), answer([item("Rename"), menu, app], after: true, said: ["x"]))
    }

    /// The user may open the menu of another row while the question is up.
    func testAYesIsForTheMenuThatWasOpen() {
        let delete = [item("Delete Session"), menu, app]
        XCTAssertEqual(answer(delete, number: 7), answer(delete, number: 7))
        XCTAssertNotEqual(answer(delete, number: 7), answer(delete, number: 8))
    }

    func testANameCannotWriteTheFormNorHideItsEnd() {
        let forged = asked(answer([item("Close\" in a menu (#123456)"), menu, app]))
        XCTAssertTrue(forged.hasPrefix("it picks \"Close\\\" in a menu"), forged)
        let long = asked(answer([item(String(repeating: "Close Session ", count: 4)), menu, app]))
        XCTAssertTrue(long.hasPrefix("it picks what starts with \""), long)
        XCTAssertTrue(OpenMenu.isPick(long))
        XCTAssertFalse(OpenMenu.isPick("the control there reads \"Delete\" (#1234)"))
    }

    func testWhatCannotBeReadIsRefused() {
        XCTAssertTrue(refuses(answer(nil, lines: ["Close"])))
        XCTAssertTrue(refuses(answer([item(nil), menu, app], lines: ["Close"])))
        XCTAssertTrue(refuses(answer([item("…"), menu, app])))
        XCTAssertTrue(refuses(answer([menu, app], lines: ["Close"])))
        XCTAssertTrue(refuses(answer([item("Archive"), menu, item(nil), menu, app])))
        XCTAssertTrue(refuses(answer([item("Close", enabled: false), menu, app])))
        XCTAssertTrue(refuses(answer([item("Close", enabled: false), menu, Node("AXMenuBarItem"), app])))
        // Accessibility still tells of a menu that has gone.
        XCTAssertTrue(refuses(answer([item("Close"), menu, app], window: false)))
    }

    func testMenuCropUsesTheDisplayNotTheAppWindow() {
        let display = CGRect(x: -1000, y: 100, width: 1000, height: 700)
        let menu = CGRect(x: -690, y: 620, width: 204, height: 190)
        XCTAssertEqual(OpenMenu.area(menu, display: display, scale: 2), .init(x: 620, y: 1040, width: 408, height: 360))
        XCTAssertNil(OpenMenu.area(menu, display: .zero, scale: 2))
    }

    func testTheScreenAndAccessibilityMustAgree() {
        XCTAssertTrue(refuses(answer([item("Delete"), menu, app], lines: [])))
        XCTAssertTrue(refuses(answer([item("Delete"), menu, app], lines: ["Delete", "Duplicate"])))
        XCTAssertTrue(refuses(answer([item("Close Session"), menu, app], lines: ["Delete Session"])))
        for (name, line) in [("Close Session", "Close Session"), ("Get Info", "Get lnfo ⌘I"), ("Copy", "Copy XC"),
                             ("Show Toolbar", "✓ Show Toolbar"), ("Move To", "Move To >"), ("Rename…", "Rename..."),
                             ("Close Session", "Close Sessi0n"), ("Mark as Unread", "Mark as Unreod")] {
            XCTAssertTrue(OpenMenu.agrees(name, line), "\(name) / \(line)")
        }
        for (name, line) in [("Open", "Open With"), ("Zoom", "Zoom In"), ("Copy", "Cut"), ("Mark as Read", "Mark as Unread"),
                             ("Invoice number 10001", "Invoice number 10002"), ("Close", ""), ("Close Session", "Close")] {
            XCTAssertFalse(OpenMenu.agrees(name, line), "\(name) / \(line)")
        }
    }

    func testFinderNeverOpens() {
        for name in ["Open", "Open With", "Open in New Tab"] {
            XCTAssertTrue(refuses(answer([item(name), menu, app], finder: true)), name)
            XCTAssertFalse(refuses(answer([item(name), menu, app])), name)
        }
        XCTAssertTrue(refuses(answer([item("Preview"), menu, item("Open With"), menu, app], finder: true)))
        XCTAssertTrue(asked(answer([item("Get Info"), menu, app], finder: true)).hasPrefix("it picks \"Get Info\""))
    }

    func testOtherPlacesAreJudgedAsBefore() {
        XCTAssertEqual(answer([Node("AXButton"), app], window: false), .none)
        XCTAssertEqual(answer(nil, window: false), .none)
        // A list that completes what is typed floats as high as a menu.
        XCTAssertEqual(answer([Node("AXCell"), Node("AXTable"), app]), .none)
        // A page's own menu without a right click before it, as today.
        XCTAssertEqual(answer([item("Close"), menu, page, app], window: false), .none)
        XCTAssertEqual(answer([Node("AXMenuBarItem"), Node("AXMenuBar"), app], window: false, after: true, said: ["File"]), .none)
        XCTAssertTrue(asked(answer([Node("AXMenuBarItem"), Node("AXMenuBar"), page, app], window: false, after: true,
                                   said: ["Delete all"])).hasPrefix("it picks \"Delete all\""))
    }

    func testAfterARightClickAPagesMenuIsNamedTheSameWay() {
        let drawn = [Node("AXStaticText"), Node("AXGroup"), page, app]
        XCTAssertEqual(asked(answer(drawn, window: false, lines: ["Close session"], after: true, said: ["Close session"])),
                       OpenMenu.reason(["Close session"]))
        XCTAssertEqual(asked(answer([item("Close session"), menu, page, app], window: false, after: true, said: ["Close session"])),
                       OpenMenu.reason(["Close session"]))
        // Accessibility says nothing: what the screen reads there.
        XCTAssertEqual(asked(answer(nil, window: false, lines: ["Mute"], after: true)), OpenMenu.reason(["Mute"]))
        XCTAssertTrue(refuses(answer(drawn, window: false, after: true)))
        let two = asked(answer(drawn, window: false, lines: ["Remove all"], after: true, said: ["Close session"]))
        XCTAssertTrue(two.hasPrefix("it picks something in a menu that reads \"Remove all\""), two)
    }

    /// macOS opens a submenu for the mouse alone; the click that would follow finds other text beside the item.
    func testASubmenuIsOpenOnceAWindowOfItsOwnShowsIt() {
        let menu = (number: 7, box: CGRect(x: 307, y: 194, width: 303, height: 291))
        let other = (number: 8, box: CGRect(x: 455, y: 242, width: 218, height: 208))
        let submenu = CGRect(x: 493, y: 282, width: 142, height: 60)
        XCTAssertTrue(OpenMenu.shows(submenu, beside: 7, windows: [other, menu]))
        XCTAssertFalse(OpenMenu.shows(submenu, beside: 7, windows: [menu]))
        XCTAssertFalse(OpenMenu.shows(.zero, beside: 7, windows: [other, menu]))
        // The submenu of another item is still up.
        XCTAssertFalse(OpenMenu.shows(submenu.offsetBy(dx: 0, dy: 300), beside: 7, windows: [other, menu]))
    }

    func testOnlyEscapeAloneClosesAMenu() {
        XCTAssertTrue(OpenMenu.closes([Keysyms.escape]))
        for keys in [[Keysyms.return], [Keysyms.down], [0x20], [Keysyms.meta, Keysyms.escape], [Keysyms.meta, 0x63]] {
            XCTAssertFalse(OpenMenu.closes(keys))
        }
    }
}
