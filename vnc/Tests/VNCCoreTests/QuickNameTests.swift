import XCTest
@testable import VNCCore

final class QuickNameTests: XCTestCase {
    private func tree(_ parts: [(Int?, String, String)]) -> NamedTree {
        var result = NamedTree()
        for (parent, role, name) in parts {
            let box = CGRect(x: 5, y: 5, width: 120, height: 24)
            var node = NamedNode(parent: parent, role: role, names: name.isEmpty ? [] : [name], frame: box)
            node.shown = box
            result.nodes.append(node)
        }
        return result
    }

    func testChromeNeedsOneWholeVisibleNameAndCompletePage() {
        var page = tree([(nil,"AXWindow",""),(0,"AXTabGroup",""),(1,"AXRadioButton","Grove"),
                         (0,"AXWebArea",""),(3,"AXLink","Lagoon")])
        func choice(_ query: String = "Grove") -> Int? { page.browserControl(query, loaded: { _ in true }) }
        XCTAssertEqual(choice(), 2)
        XCTAssertNil(choice("Gro"))
        XCTAssertNil(page.browserControl("Grove", loaded: { _ in false }))
        page.nodes[1].role = "AXToolbar"
        page.nodes[2].role = "AXButton"
        XCTAssertEqual(choice(), 2)
        page.nodes[4].names = ["Grove"]
        XCTAssertNil(choice())
        page.nodes[4].parent = 1
        page.nodes[4].role = "AXButton"
        XCTAssertNil(choice())
        page.nodes[4].names = []
        page.nodes[2].shown = nil
        XCTAssertNil(choice())
        page.nodes[2].shown = page.nodes[2].frame
        page.nodes[2].names = ["Delete"]
        XCTAssertNil(choice("Delete"))
    }

    func testOneCellNotTwoAndNoPartialOrRiskyValue() {
        for role in ["AXList", "AXTable", "AXOutline"] {
            var list = tree([(nil,"AXWindow",""),(0,role,""),(1,"AXRow",""),(2,"AXCell",""),(2,"AXCell","")])
            list.nodes[3].value = "Grove"
            XCTAssertEqual(list.cellSelection("Grove"), .select(row: 2, table: 1))
            XCTAssertNil(list.cellSelection("Gro"))
            list.nodes[4].value = "Grove"
            XCTAssertNil(list.cellSelection("Grove"))
            list.nodes[4].value = ""
            list.nodes[3].shown = nil
            XCTAssertNil(list.cellSelection("Grove"))
            list.nodes[3].shown = list.nodes[3].frame
            list.nodes[3].value = "Send"
            XCTAssertNil(list.cellSelection("Send"))
            list.nodes[3].value = ""
            var label = list.nodes[3]
            label.parent = 3
            label.role = "AXStaticText"
            label.names = ["Grove"]
            list.nodes.append(label)
            XCTAssertEqual(list.cellSelection("Grove"), .select(row: 2, table: 1))
            list.complete = false
            XCTAssertNil(list.cellSelection("Grove"))
        }
    }

    func testUnnamedFrontButtonIsNotProofOfAbsence() {
        let front = tree([(nil,"AXWindow",""),(0,"AXButton","")])
        XCTAssertEqual(front.press("Next", rows: true), .mouse(.noName))
        XCTAssertFalse(front.clearMiss("Next", browser: false, loaded: { _ in false }))
    }

    func testCommonPageWordsMustNotChooseATab() {
        for word in ["Next", "Back", "Continue", "Settings", "OK", "Done", "Share", "Join", "Start", "Call", "Cancel", "Finish"] {
            let page = tree([(nil,"AXWindow",""),(0,"AXTabGroup",""),(1,"AXRadioButton",word),(0,"AXWebArea",""),(3,"AXButton","")])
            XCTAssertNil(page.browserControl(word.lowercased(), loaded: { _ in true }), word)
        }
    }

    func testSwitchRequiresARealMiss() {
        var front = tree([(nil,"AXWindow",""),(0,"AXWebArea",""),(1,"AXButton","Delta")])
        func miss() -> Bool { front.clearMiss("Grove", browser: true, loaded: { _ in true }) }
        XCTAssertTrue(miss())
        XCTAssertFalse(front.clearMiss("Buy", browser: true, loaded: { _ in true }))
        XCTAssertFalse(front.clearMiss("Grove", browser: true, loaded: { _ in false }))
        front.complete = false
        XCTAssertFalse(miss())
        front.complete = true
        front.nodes[2].names = ["Grove"]
        XCTAssertFalse(miss())
        front.nodes[2].role = "AXSheet"
        front.nodes[2].names = []
        XCTAssertFalse(miss())
    }

    func testHoverReusesOnlyAnUnchangedHarmlessStrip() {
        let box = Framebuffer.Rect(x: 0, y: 10, width: 80, height: 20)
        let first = Framebuffer(width: 80, height: 100)
        var now = first
        now.set(x: 0, y: 0, color: 1)
        XCTAssertTrue(PressRules.sameStrip("Grove", first, now, box))
        XCTAssertFalse(PressRules.sameStrip("Delete", first, now, box))
        now.set(x: 0, y: 12, color: 1)
        XCTAssertFalse(PressRules.sameStrip("Grove", first, now, box))
    }
}
