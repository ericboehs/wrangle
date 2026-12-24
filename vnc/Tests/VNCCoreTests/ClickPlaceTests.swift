import CoreGraphics
import XCTest

@testable import VNCCore

final class ClickPlaceTests: XCTestCase {
    private let box = CGRect(x: 700, y: 500, width: 60, height: 24)
    private let point = CGPoint(x: 730, y: 512)
    private func place(_ row: [String], frame: CGRect? = nil, said: [String] = ["Delete"], lines: [String] = ["Delete"]) -> ClickPlace {
        ClickPlace(frame: frame ?? box, said: said, row: row, lines: lines)
    }

    /// A row that came in while the question was up puts another Delete at the very same place.
    func testAYesIsForTheRowAndNotTheSpot() {
        let asked = place(["Invoice for May"]).reason(at: point)
        XCTAssertEqual(asked, place(["Invoice for May"]).reason(at: point))
        XCTAssertNotEqual(asked, place(["Invoice for June"]).reason(at: point))
        XCTAssertNotEqual(asked, place(["Invoice for May"], frame: box.offsetBy(dx: 0, dy: 3)).reason(at: point))
        XCTAssertTrue(asked.hasPrefix("several places say it; this is the one at 730,512 on the screen, beside \"Invoice for May\" (#"), asked)
    }

    func testWhatIsThereAfterTheGlideMustBeTheSame() {
        let before = place(["Invoice for May"])
        XCTAssertTrue(place(["Invoice for May"], lines: ["Delete it"]).same(as: before))
        XCTAssertFalse(place(["Invoice for June"]).same(as: before))
        XCTAssertFalse(place(["Invoice for May"], said: ["Archive"]).same(as: before))
        XCTAssertFalse(place(["Invoice for May"], frame: box.offsetBy(dx: 0, dy: 24)).same(as: before))
        // Nothing to go by from accessibility: the screen must say the same.
        let silent = ClickPlace(frame: box, said: [], row: [], lines: ["Delete"])
        XCTAssertTrue(silent.same(as: silent))
        XCTAssertFalse(ClickPlace(frame: box, said: [], row: [], lines: ["Pay"]).same(as: silent))
    }

    func testTheRowOnTheScreenIsWhatIsLevelWithThePoint() {
        let lines = [("Delete", 700, 500), ("May", 300, 502), ("Invoice", 100, 501), ("June", 300, 540)].map {
            OCRLine(text: $0.0, confidence: 1, x: $0.1, y: $0.2, w: 60, h: 20)
        }
        XCTAssertEqual(ClickPlace.beside(VNCBatchPoint(x: 730, y: 512), lines: lines), ["Invoice", "May"])
    }
}
