import CoreGraphics
import XCTest
@testable import VNCCore

final class WebReachTests: XCTestCase {
    let view = CGRect(x: 0, y: 50, width: 600, height: 500)
    func link(_ y: Double, name: String = "Billing and licensing") -> NamedNode {
        NamedNode(role: "AXLink", names: [name], frame: CGRect(x: 80, y: y, width: 180, height: 24))
    }

    func page(_ items: [NamedNode], limit: Int = 100) -> NamedTree {
        let nodes = [NamedNode(role: "AXScrollArea", frame: view), NamedNode(role: "AXWebArea", frame: view)] + items
        return NamedTree.walk([0], display: view, limit: limit, expired: { false }) { i in
            (nodes[i], i == 0 ? [1] : i == 1 ? Array(2..<nodes.count) : [])
        }.tree
    }

    func find(_ tree: NamedTree, loaded: Bool = true, collapsed: Bool = false) -> NamedTarget? {
        tree.beyond("billing", loaded: { _ in loaded }, collapsed: { _ in collapsed })
    }

    func testReadOffscreenRowsBeforeDecidingThereIsOnlyOneLink() {
        let row = NamedNode(role: "AXRow", frame: link(1200).frame)
        let nodes = [NamedNode(role: "AXScrollArea", frame: view), NamedNode(role: "AXWebArea", frame: view), link(900), row, link(1200)]
        func walk(_ whole: Bool, limit: Int = 10) -> NamedTree {
            NamedTree.walk([0], display: view, limit: limit, includeOffscreenRows: whole, expired: { false }) { i in
                (nodes[i], [[1], [2, 3], [], [4], []][i])
            }.tree
        }
        XCTAssertFalse(walk(false).readEntireDocument)
        XCTAssertFalse(walk(true, limit: 4).readEntireDocument)
        XCTAssertTrue(walk(true).readEntireDocument)
        XCTAssertNil(find(walk(true)))
    }

    func testOneControlAboveOrBelowTheView() throws {
        let below = try XCTUnwrap(find(page([link(800)])))
        XCTAssertNotNil(find(page([link(-200)])))
        XCTAssertNil(find(page([link(540)])))
        XCTAssertNil(find(page([link(100), link(800)])))
        XCTAssertNil(find(page([link(900, name: "Billing"), link(800)])))
        XCTAssertNil(find(page([NamedNode(role: "AXStaticText", names: ["Your billing"], frame: view), link(800)])))
        XCTAssertNil(find(page([link(800), link(900)], limit: 3)))
        XCTAssertNil(find(page([link(800)]), loaded: false))
        XCTAssertNil(find(page([link(800)]), collapsed: true))
        XCTAssertFalse(below.follows(below))
        var visible = link(200)
        visible.titled = true
        let now = try page([visible]).certain("billing", loaded: { _ in true }).get()
        XCTAssertTrue(now.follows(below))
        XCTAssertTrue(now.accountsForScroll([]))
        XCTAssertTrue(now.accountsForScroll([now.point]))
        XCTAssertFalse(now.accountsForScroll([.zero]))
        XCTAssertFalse(now.accountsForScroll([now.point, now.point]))
        var icon = link(200)
        icon.titled = false
        let button = try page([icon]).certain("billing", loaded: { _ in true }).get()
        XCTAssertFalse(button.accountsForScroll([]))
        XCTAssertFalse(now.follows(try XCTUnwrap(find(page([link(800, name: "Billing")])))))
    }

    func testNotHiddenDisabledRiskyOrBehindAMenu() {
        var item = link(900)
        item.frame.origin.x = -9999
        XCTAssertNil(find(page([item])))
        item.frame = .zero
        XCTAssertNil(find(page([item])))
        item = link(900)
        item.hidden = true
        XCTAssertNil(find(page([item])))
        item.hidden = false
        item.enabled = false
        XCTAssertNil(find(page([item])))
        XCTAssertNil(find(page([link(900, name: "Delete billing")])))
        for role in ["AXMenu", "AXSheet", "AXRow"] {
            XCTAssertNil(find(page([link(900), NamedNode(role: role, frame: item.frame)])))
        }
    }
}
