import CoreGraphics
import XCTest
@testable import VNCCore

final class WebReachTests: XCTestCase {
    let view = CGRect(x: 0, y: 50, width: 600, height: 500)
    func link(_ y: Double, name: String = "Billing and licensing") -> NamedNode {
        var node = NamedNode(role: "AXLink", names: [name], frame: CGRect(x: 80, y: y, width: 180, height: 24))
        node.titled = true
        return node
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

    /// On the screen plain text may be clicked where it is; nothing moves for it, and no heading gives way to it.
    func testPlainTextNeitherMovesThePageNorWinsFromAHeading() throws {
        func text(_ y: Double) -> NamedNode {
            NamedNode(role: "AXStaticText", names: ["billing"], frame: CGRect(x: 80, y: y, width: 80, height: 20))
        }
        XCTAssertNoThrow(try page([text(200)]).certain("billing", loaded: { _ in true }).get())
        XCTAssertNil(find(page([text(900)])))
        let heading = NamedNode(role: "AXHeading", names: ["billing"], frame: CGRect(x: 80, y: 100, width: 80, height: 30))
        XCTAssertNil(page([heading, text(200)]).besideText("billing", loaded: { _ in true }, inert: { _ in true }))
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

    @MainActor func testAWebClickChecksEvenOneExactLineButNotANumberedClick() async throws {
        let frame = Framebuffer(width: 600, height: 500)
        let lines = [OCRLine(text: "Billing", confidence: 1, x: 80, y: 100, w: 80, h: 24),
                     OCRLine(text: "Billing and licensing", confidence: 1, x: 80, y: 200, w: 180, h: 24)]
        func decide(_ review: Bool, number: Int? = nil) async throws -> VNCSaysDecision {
            try await VNCBatchRunner.resolveSays(query: "billing", number: number, frame: frame, previousFrame: nil,
                recognize: { _ in lines }, refresh: { frame }, reviewExact: review).decision
        }
        guard case .ambiguous(let places) = try await decide(true), places.count == 2,
            case .found(let ordinary) = try await decide(false), ordinary.y == 100,
            case .found(let second) = try await decide(true, number: 2), second.y == 200 else { return XCTFail() }
    }

    func testOnlyInertTextCanBeSetAside() {
        var heading = link(100, name: "Billing")
        heading.role = "AXHeading"
        let places = [CGPoint(x: 120, y: 110), CGPoint(x: 120, y: 210)]
        func pick(_ tree: NamedTree, inert: Bool = true, loaded: Bool = true, extra: [CGPoint] = []) -> NamedTarget? {
            guard let text = tree.besideText("billing", loaded: { _ in loaded }, inert: { _ in inert }),
                text.accounts(for: places + extra, readingControl: false) else { return nil }
            return text.target
        }
        let pair = page([heading, link(200)])
        XCTAssertEqual(pick(pair)?.control, 3)
        let text = pair.besideText("billing", loaded: { _ in true }, inert: { _ in true })
        XCTAssertEqual(text?.accounts(for: [places[0]], readingControl: true), true)
        XCTAssertEqual(text?.accounts(for: [places[0]], readingControl: false), false)
        XCTAssertEqual(text?.accounts(for: [places[0], .zero], readingControl: true), false)
        XCTAssertNotNil(pick(page([heading, link(200, name: "Billing")])))
        XCTAssertNil(pick(pair, inert: false))
        XCTAssertNil(pick(pair, loaded: false))
        XCTAssertNil(pick(pair, extra: [.zero]))
        XCTAssertNil(pick(page([heading, link(200, name: "Delete billing")])))
        XCTAssertNil(pick(page([heading, link(200), link(300)])))
        XCTAssertTrue(page([link(100), link(200)]).competingOnPage("billing"))
        XCTAssertFalse(page([link(100), link(900)]).competingOnPage("billing"))
        var field = link(100, name: "Billing")
        field.role = "AXTextField"
        XCTAssertTrue(page([field, link(200)]).competingOnPage("billing"))
        heading.role = "AXStaticText"
        XCTAssertNotNil(pick(page([heading, link(200)])))
        for role in ["AXButton", "AXLink", "AXRow", "AXTab", "AXCell", "AXLabel", "AXColumn", "AXTextField"] {
            var tree = page([heading, link(200), NamedNode(role: role, frame: heading.frame)])
            tree.nodes[2].parent = 4
            XCTAssertNil(pick(tree), role)
        }
        heading.presses = true
        XCTAssertNil(pick(page([heading, link(200)])))
    }

    func testPortraitOnlyWithoutTheLiteralNameOnACompletePage() {
        for query in ["My Avatar", "my profile picture"] {
            XCTAssertTrue(page([link(100)]).needsPortrait(query, loaded: { _ in true }))
            XCTAssertFalse(page([link(100)]).needsPortrait(query, loaded: { _ in false }))
            XCTAssertFalse(page([link(100)], limit: 2).needsPortrait(query, loaded: { _ in true }))
            for y in [100.0, 900.0] {
                XCTAssertFalse(page([link(y, name: query)]).needsPortrait(query, loaded: { _ in true }))
            }
        }
        XCTAssertFalse(page([link(100)]).needsPortrait("profile", loaded: { _ in true }))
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
