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
        XCTAssertTrue(place(["Invoice for May"], lines: ["Delete it"]).same(as: before, element: false))
        // A list may use one element again for another row.
        XCTAssertFalse(place(["Invoice for June"]).same(as: before, element: true))
        XCTAssertFalse(place(["Invoice for May"], said: ["Archive"]).same(as: before, element: true))
        XCTAssertFalse(place(["Invoice for May"], frame: box.offsetBy(dx: 0, dy: 24)).same(as: before, element: true))
        // Nothing to go by from accessibility: the screen must say the same.
        let silent = ClickPlace(frame: box, said: [], row: [], lines: ["Delete"])
        XCTAssertTrue(silent.same(as: silent, element: true))
        XCTAssertFalse(ClickPlace(frame: box, said: [], row: [], lines: ["Pay"]).same(as: silent, element: true))
    }

    /// A player's time runs on while the pointer glides to its Pause button.
    func testATimeThatRunsOnIsNoChange() {
        func player(_ time: String) -> ClickPlace {
            ClickPlace(frame: box, said: ["Pause"], row: [time], beside: [time], lines: [])
        }
        XCTAssertTrue(player("0:13 / 3:40").same(as: player("0:12 / 3:40"), element: false))
        XCTAssertTrue(player("0:12").same(as: player(""), element: true))
    }

    /// With no row to read, the text level with it tells one row from the next.
    func testTheTextBesideItTellsRowsApart() {
        func row(_ beside: String) -> ClickPlace {
            ClickPlace(frame: box, said: ["Delete"], row: [], beside: [beside], lines: ["Delete"])
        }
        XCTAssertNotEqual(row("May").reason(at: point), row("June").reason(at: point))
        XCTAssertFalse(row("June").same(as: row("May"), element: false))
        XCTAssertTrue(row("June").same(as: row("May"), element: true))
    }

    func testTheRowOnTheScreenIsWhatIsLevelWithThePoint() {
        let lines = [("Delete", 700, 500), ("May", 300, 502), ("Invoice", 100, 501), ("June", 300, 540)].map {
            OCRLine(text: $0.0, confidence: 1, x: $0.1, y: $0.2, w: 60, h: 20)
        }
        XCTAssertEqual(ClickPlace.beside(VNCBatchPoint(x: 730, y: 512), lines: lines), ["Invoice", "May"])
    }
}
