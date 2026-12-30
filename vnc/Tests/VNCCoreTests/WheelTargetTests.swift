import XCTest
@testable import VNCCore

final class WheelTargetTests: XCTestCase {
    func testPreferPointerThenLargestMovablePane() {
        let rail = WheelTarget(box: CGRect(x: 0, y: 0, width: 90, height: 500), value: 0.4)
        let main = WheelTarget(box: CGRect(x: 90, y: 0, width: 600, height: 500), value: 1)
        let cursor = CGPoint(x: 20, y: 100)
        XCTAssertEqual(WheelTarget.pick([main, rail], cursor: cursor, to: .up), 1)
        XCTAssertEqual(WheelTarget.pick([main, rail], cursor: nil, to: .top), 0)
        XCTAssertEqual(WheelTarget.pick([main, rail], cursor: nil, to: .bottom), 1)
        XCTAssertEqual(WheelTarget.pick([main], cursor: nil, to: .bottom), nil)
        XCTAssertTrue(main.atEnd(.bottom))
        XCTAssertFalse(rail.atEnd(.top))
    }

    func testBlankSpaceOverAnOverlappingPaneStillBelongsToThatPaneAtItsEnd() {
        let chat = WheelTarget(box: CGRect(x: 0, y: 0, width: 900, height: 600), value: 1)
        let rail = WheelTarget(box: CGRect(x: 0, y: 0, width: 90, height: 600), value: 0.5)
        XCTAssertEqual(WheelTarget.pick([chat, rail], cursor: CGPoint(x: 50, y: 120), to: .top), 1)
        XCTAssertEqual(WheelTarget.pick([chat, rail], cursor: CGPoint(x: 400, y: 120), to: .bottom), 0)
    }

    func testOnlyClimbActualAncestorsWhenInnerIsAtEnd() {
        let box = CGRect(x: 0, y: 0, width: 500, height: 500)
        for direction in [WheelMove.up, .top, .down, .bottom] {
            let end = WheelTarget(box: box, value: direction == .up || direction == .top ? 0 : 1)
            let outer = WheelTarget(box: box, value: 0.4)
            XCTAssertEqual(WheelTarget.ancestor([end, end, outer], to: direction), 2)
            XCTAssertEqual(WheelTarget.ancestor([end, end], to: direction), 0)
            XCTAssertEqual(WheelTarget.ancestor([outer, end], to: direction), 0)
        }
    }

    func testWheelAvoidsControlsAndRejectsUncheckedPoints() {
        for role in ["AXSlider", "AXStepper", "AXIncrementor", "AXComboBox", "AXPopUpButton", "AXDateField",
                     "AXTimeField", "AXTextField", "AXPicker", "AXMap", "AXVideo", "AXCanvas", "AXSpinButton"] {
            XCTAssertTrue(WheelTarget.takesWheel(role), role)
        }
        XCTAssertTrue(WheelTarget.takesWheel("AXGroup", detail: "interactive map"))
        XCTAssertFalse(WheelTarget.takesWheel("AXStaticText"))
        XCTAssertFalse(WheelTarget.takesWheel("AXGenericElement", detail: "Maple"))
        let box = CGRect(x: 0, y: 0, width: 500, height: 500)
        let cursor = CGPoint(x: 100, y: 100)
        XCTAssertNil(WheelTarget.safePoint(in: box, cursor: cursor) { _ in false })
        let point = WheelTarget.safePoint(in: box, cursor: cursor) { $0.x > 300 }
        XCTAssertGreaterThan(point?.x ?? 0, 300)
        let label = CGPoint(x: cursor.x, y: cursor.y + 42)
        XCTAssertEqual(WheelTarget.safePoint(in: box, cursor: cursor) { $0 == label }, label)
    }

    func testDeepPagesControlsAndDeadlines() {
        func clear(_ hit: Int?, pane: Int?, blocked: Set<Int> = [], expired: Bool = false) -> Bool {
            WheelTarget.clearPath(from: hit, pane: pane.map { pane in { $0 == pane } }, blocks: { blocked.contains($0) },
                                  parent: { $0 == 0 ? nil : $0 - 1 }, expired: { expired })
        }
        XCTAssertTrue(clear(150, pane: 40))
        XCTAssertTrue(clear(60, pane: 40, blocked: [12]), "only what lies inside the pane counts")
        XCTAssertFalse(clear(60, pane: 40, blocked: [55]))
        XCTAssertFalse(clear(60, pane: 99), "another pane")
        XCTAssertTrue(clear(150, pane: nil))
        XCTAssertFalse(clear(150, pane: nil, blocked: [3]))
        XCTAssertTrue(clear(nil, pane: nil), "an app that tells nothing")
        XCTAssertFalse(clear(nil, pane: 40))
        XCTAssertFalse(clear(60, pane: 40, expired: true))
        XCTAssertFalse(clear(900, pane: 40))
    }

    func testBarlessContentEndMustBeVisible() {
        let box = CGRect(x: 20, y: 60, width: 400, height: 500)
        let target = WheelTarget(box: box, content: CGRect(x: 20, y: -820, width: 400, height: 1300))
        XCTAssertTrue(target.atEnd(.bottom))
        XCTAssertFalse(target.atEnd(.top))
        XCTAssertFalse(WheelTarget(box: box).atEnd(.top))
    }
}
