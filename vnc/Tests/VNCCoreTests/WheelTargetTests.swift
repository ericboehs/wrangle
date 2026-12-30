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

    func testBarlessContentEndMustBeVisible() {
        let box = CGRect(x: 20, y: 60, width: 400, height: 500)
        let target = WheelTarget(box: box, content: CGRect(x: 20, y: -820, width: 400, height: 1300))
        XCTAssertTrue(target.atEnd(.bottom))
        XCTAssertFalse(target.atEnd(.top))
        XCTAssertFalse(WheelTarget(box: box).atEnd(.top))
    }
}
