import CoreGraphics
import XCTest
@testable import VNCCore

final class PartnerTests: XCTestCase {
    private struct Item { let role: String; let names: [String]; let box: CGRect; var holds: [Item] = []; var enabled = true }

    private func tree(_ page: Item) -> NamedTree {
        NamedTree.walk([page], display: CGRect(x: 0, y: 0, width: 2000, height: 2000), limit: 500, expired: { false }) { item in
            var node = NamedNode(role: item.role, subrole: "", names: item.names, value: "", help: "", frame: item.box, hidden: false,
                                 enabled: item.enabled)
            node.presses = item.role == "AXButton"
            return (node, item.holds)
        }.tree
    }

    private func card(_ name: String, x: Double, edit: Bool = true, button: String = "Edit") -> Item {
        var holds = [Item(role: "AXStaticText", names: [name], box: CGRect(x: x, y: 100, width: 100, height: 20))]
        if edit { holds.append(Item(role: "AXButton", names: [button], box: CGRect(x: x, y: 200, width: 60, height: 30))) }
        return Item(role: "AXGroup", names: [], box: CGRect(x: x, y: 80, width: 180, height: 200), holds: holds)
    }

    private func page(_ cards: [Item]) -> NamedTree {
        tree(Item(role: "AXWindow", names: ["Shop"], box: CGRect(x: 0, y: 0, width: 1500, height: 900), holds: [
            Item(role: "AXWebArea", names: [], box: CGRect(x: 0, y: 0, width: 1500, height: 900), holds: cards),
        ]))
    }

    private func x(_ tree: NamedTree, _ query: String, _ near: String) -> Double? {
        tree.partner(of: query, near: near).map { tree.nodes[$0].frame.minX }
    }

    func testTheButtonOfTheNamedCard() {
        let shop = page([card("Rose tea", x: 0), card("Blue lamp", x: 200), card("Green chair", x: 400)])
        XCTAssertEqual(x(shop, "Edit", "Blue lamp"), 200)
        XCTAssertEqual(x(shop, "Edit", "green"), 400)
        XCTAssertNil(x(shop, "Edit", "Red door"))
        XCTAssertNil(x(shop, "Remove", "Blue lamp"))
    }

    func testNeverTheNextCardsButton() {
        let shop = page([card("Rose tea", x: 0), card("Blue lamp", x: 200, edit: false), card("Green chair", x: 400)])
        XCTAssertNil(x(shop, "Edit", "Blue lamp"))
        // Even when only one is left on the whole page.
        XCTAssertNil(x(page([card("Rose tea", x: 0), card("Blue lamp", x: 200, edit: false)]), "Edit", "Blue lamp"))
    }

    func testWordsOnTwoCardsDecideNothing() {
        let shop = page([card("Rose tea", x: 0), card("Rose lamp", x: 200)])
        XCTAssertNil(x(shop, "Edit", "Rose"))
        XCTAssertEqual(x(shop, "Edit", "Rose lamp"), 200)
    }

    func testAButtonThatNamesItsCard() {
        let shop = page([card("Tea", x: 0, button: "Edit Rose tea"), card("Lamp", x: 200, button: "Edit Blue lamp")])
        XCTAssertEqual(x(shop, "Edit", "Blue lamp"), 200)
    }

    func testAnUnfinishedReadDecidesNothing() {
        var shop = page([card("Rose tea", x: 0), card("Blue lamp", x: 200)])
        shop.complete = false
        XCTAssertNil(shop.partner(of: "Edit", near: "Blue lamp"))
    }

    /// As a browser gives it: no boxes around the cards.
    private func flat(_ parts: [(String, String, Double, Double, Double)]) -> NamedTree {
        page(parts.map { role, name, x, y, height in Item(role: role, names: [name], box: CGRect(x: x, y: y, width: 90, height: height)) })
    }
    private func cards(_ names: [(String, Double, Double, Bool)]) -> [(String, String, Double, Double, Double)] {
        names.flatMap { name, x, y, edit in
            [("AXStaticText", name, x, y, 21), ("AXStaticText", "Every month", x, y + 40, 16)] + (edit ? [("AXButton", "Edit", x, y + 70, 24)] : [])
        }
    }
    private func spot(_ tree: NamedTree, _ near: String) -> [Double]? {
        tree.partner(of: "Edit", near: near).map { [tree.nodes[$0].frame.minX, tree.nodes[$0].frame.minY] }
    }

    func testCardsWithoutBoxes() {
        let shop = flat([("AXStaticText", "Change your Blue lamp and other things here", 0, 10, 21)] + cards([
            ("Rose tea", 0, 100, true), ("Blue lamp", 200, 100, true), ("Paper", 400, 100, false),
            ("Oil", 0, 300, true), ("Soap", 200, 300, true), ("Olives", 400, 300, true)]))
        XCTAssertEqual(spot(shop, "Blue lamp"), [200, 170])
        XCTAssertEqual(spot(shop, "Soap"), [200, 370])
        XCTAssertEqual(spot(shop, "Olives"), [400, 370])
        // It has none: the one below belongs to the next card.
        XCTAssertNil(spot(shop, "Paper"))
        // Said on every card.
        XCTAssertNil(spot(shop, "Every month"))
    }

    func testRowsWithoutBoxes() {
        func row(_ name: String, _ y: Double, edit: Bool = true) -> [(String, String, Double, Double, Double)] {
            [("AXStaticText", name, 0, y, 21), ("AXStaticText", "monthly", 150, y, 21)] + (edit ? [("AXButton", "Edit", 300, y - 2, 25)] : [])
        }
        let list = flat(row("Rose tea", 100) + row("Paper", 140, edit: false) + row("Blue lamp", 180))
        XCTAssertEqual(spot(list, "Rose tea"), [300, 98])
        XCTAssertEqual(spot(list, "Blue lamp"), [300, 178])
        XCTAssertNil(spot(list, "Paper"))
    }

    func testTwoCardsInOneRow() {
        let list = flat([("AXStaticText", "Rose tea", 0, 100, 21), ("AXStaticText", "Paper", 150, 100, 21), ("AXButton", "Edit", 300, 98, 25),
                         ("AXStaticText", "Lamp", 450, 100, 21), ("AXButton", "Edit", 600, 98, 25)])
        XCTAssertNil(spot(list, "Rose tea"))
        XCTAssertEqual(spot(list, "Lamp"), [600, 98])
    }

    func testTheListSaysWhatIsClose() {
        func line(_ text: String, _ x: Int, _ y: Int) -> OCRLine { OCRLine(text: text, confidence: 1, x: x, y: y, w: 80, h: 20) }
        let lines = [line("Rose tea", 0, 100), line("Edit", 0, 160), line("Blue lamp", 300, 100), line("Edit", 300, 160)]
        let list = VNCSays.surroundings(of: VNCSays.places(query: "Edit", in: lines), in: lines)
        XCTAssertEqual(list.count, 2)
        XCTAssertTrue(list[0].hasPrefix("  1. \"Edit\" close to \"Rose tea\""), list[0])
        XCTAssertTrue(list[1].hasPrefix("  2. \"Edit\" close to \"Blue lamp\""), list[1])
    }

    func testNearGoesWithWordsAlone() throws {
        let steps = try VNCBatch.parse(#"[{"action":"click","says":"Edit","near":"Blue lamp"}]"#, asciiOnly: false)
        XCTAssertEqual(steps[0].near, "Blue lamp")
        XCTAssertEqual(VNCBatchReport.describe(steps[0], state: nil), #"click "Edit" for "Blue lamp""#)
        for bad in [#"[{"action":"click","says":"Edit","near":"A","number":2}]"#, #"[{"action":"click","x":1,"y":2,"near":"A"}]"#,
                    #"[{"action":"click","says":"Edit","near":" "}]"#, #"[{"action":"key","key":"a","near":"A"}]"#] {
            XCTAssertThrowsError(try VNCBatch.parse(bad, asciiOnly: false), bad)
        }
    }
}
