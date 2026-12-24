import XCTest
@testable import VNCCore

final class PlacementTests: XCTestCase {
    private let area = CGRect(x: 0, y: 25, width: 1200, height: 800)
    private let other = CGRect(x: 1200, y: 0, width: 2400, height: 1600)
    private let window = CGRect(x: 100, y: 125, width: 600, height: 400)

    private func frame(_ name: String, _ areas: [CGRect]? = nil) -> CGRect? {
        Placement(rawValue: name)?.frame(for: window, areas: areas ?? [area, other])
    }

    func testGridPositions() {
        XCTAssertEqual(frame("full"), area)
        XCTAssertEqual(frame("top-half"), CGRect(x: 0, y: 25, width: 1200, height: 400))
        XCTAssertEqual(frame("bottom-right"), CGRect(x: 600, y: 425, width: 600, height: 400))
        XCTAssertEqual(frame("last-third"), CGRect(x: 800, y: 25, width: 400, height: 800))
        XCTAssertEqual(frame("second-fourth"), CGRect(x: 300, y: 25, width: 300, height: 800))
        XCTAssertEqual(frame("bottom-center-sixth"), CGRect(x: 400, y: 425, width: 400, height: 400))
    }

    func testPositionsThatDependOnTheWindow() {
        XCTAssertEqual(frame("center"), CGRect(x: 300, y: 225, width: 600, height: 400))
        XCTAssertEqual(frame("move-right"), CGRect(x: 600, y: 125, width: 600, height: 400))
        XCTAssertEqual(frame("max-height"), CGRect(x: 100, y: 25, width: 600, height: 800))
        XCTAssertEqual(frame("larger"), CGRect(x: 40, y: 85, width: 720, height: 480))
        XCTAssertEqual(frame("next-display"), CGRect(x: 1400, y: 200, width: 1200, height: 800))
        XCTAssertNil(frame("next-display", [area]))
    }

    func testAFrameStaysOnItsScreen() {
        // Too large for the screen: its top left, never above or left of it.
        XCTAssertEqual(Placement.inside(CGRect(x: 900, y: 425, width: 600, height: 900), areas: [area]),
                       CGRect(x: 600, y: 25, width: 600, height: 900))
        // The display is gone.
        XCTAssertEqual(Placement.inside(CGRect(x: 5000, y: 100, width: 600, height: 400), areas: [area]),
                       CGRect(x: 600, y: 100, width: 600, height: 400))
        // A display above and to the left has negative coordinates.
        let above = CGRect(x: -300, y: -1000, width: 1600, height: 975)
        XCTAssertEqual(Placement(rawValue: "bottom-half")?.frame(for: CGRect(x: 0, y: -900, width: 500, height: 400),
                                                                 areas: [area, above]),
                       CGRect(x: -300, y: -513, width: 1600, height: 488))
        XCTAssertTrue(Placement.near(CGRect(x: 0, y: 25, width: 593, height: 790), CGRect(x: 0, y: 25, width: 600, height: 800)))
        XCTAssertFalse(Placement.near(window, area))
    }

    func testABatchPlacesTheWindow() throws {
        XCTAssertEqual(try LocalBatch.parse(#"[{"action":"place","to":"top-half"}]"#),
                       [.place(try XCTUnwrap(Placement(rawValue: "top-half")), number: 1)])
        XCTAssertThrowsError(try LocalBatch.parse(#"[{"action":"place","to":"middle"}]"#))
    }
}
