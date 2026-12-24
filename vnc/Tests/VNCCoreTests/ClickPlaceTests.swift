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

    /// A row that shows its time under the mouse, and a card that lifts, are still what was found.
    func testAHoverMayShowATimeOrLiftACard() {
        let first = place(["Invoice for May"])
        let lifted = box.offsetBy(dx: 0, dy: -2)
        for row in [["Invoice for May"], ["Invoice for May", "2:31 PM"], ["Invoice for May 14:31"], ["Invoice for May 9am"]] {
            XCTAssertTrue(place(row).hovered(from: first, element: true), "\(row)")
            XCTAssertTrue(first.hovered(from: place(row), element: true), "\(row)")
            XCTAssertTrue(place(row, frame: lifted).hovered(from: first, element: true), "\(row)")
        }
        XCTAssertTrue(place(["Invoice for May"], frame: box.insetBy(dx: -4, dy: -4)).hovered(from: first, element: true))
    }

    func testAHoverNeverMakesItAnotherRow() {
        let first = place(["Invoice for May"])
        let lifted = box.offsetBy(dx: 0, dy: -2)
        XCTAssertFalse(place(["Invoice for June"]).hovered(from: first, element: true))
        XCTAssertFalse(place(["Invoice for June", "2:31 PM"], frame: lifted).hovered(from: first, element: true))
        XCTAssertFalse(place(["Invoice for May"], said: ["Archive"]).hovered(from: first, element: true))
        // Another element, or one that moved further than a hover lifts it.
        XCTAssertFalse(place(["Invoice for May"], frame: lifted).hovered(from: first, element: false))
        XCTAssertFalse(place(["Invoice for May", "2:31 PM"]).hovered(from: first, element: false))
        XCTAssertFalse(place(["Invoice for May"], frame: box.offsetBy(dx: 0, dy: 5)).hovered(from: first, element: true))
        XCTAssertFalse(place(["Invoice for May"], frame: box.insetBy(dx: -5, dy: 0)).hovered(from: first, element: true))
        XCTAssertFalse(place(["Standup 9:00 PM"]).hovered(from: place(["Standup 9:00 AM"]), element: true))
        // No row to read: the text level with it must be the same once it moved.
        func bare(_ beside: [String], _ frame: CGRect) -> ClickPlace {
            ClickPlace(frame: frame, said: ["Delete"], row: [], beside: beside, lines: ["Delete"])
        }
        XCTAssertFalse(bare(["June"], lifted).hovered(from: bare(["May"], box), element: true))
        XCTAssertTrue(bare(["May", "2:31 PM"], lifted).hovered(from: bare(["May"], box), element: true))
        // Nothing from accessibility: the screen must say the same.
        let silent = ClickPlace(frame: nil, said: [], row: [], beside: ["May"], lines: ["Open"])
        XCTAssertTrue(silent.hovered(from: silent, element: false))
        XCTAssertFalse(ClickPlace(frame: nil, said: [], row: [], beside: ["May"], lines: ["Pay"]).hovered(from: silent, element: true))
        XCTAssertFalse(ClickPlace(frame: box, said: [], row: [], beside: ["May"], lines: ["Open"]).hovered(from: silent, element: true))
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

    /// Rows that differ only in a number: another button there is another row's.
    func testAnotherNumberIsAnotherRow() {
        func row(_ name: String, read: Bool) -> ClickPlace {
            ClickPlace(frame: box, said: ["View"], row: read ? [name] : [], beside: [name], lines: ["View"])
        }
        for read in [true, false] {
            XCTAssertFalse(row("Invoice 101", read: read).same(as: row("Invoice 102", read: read), element: false))
            XCTAssertFalse(row("Invoice 101", read: read).hovered(from: row("Invoice 102", read: read), element: false))
            XCTAssertTrue(row("Invoice 102", read: read).same(as: row("Invoice 102", read: read), element: false))
            XCTAssertTrue(row("45 % done", read: read).same(as: row("44 % done", read: read), element: true))
        }
        let was = screen(["Invoice 101", "Invoice 102"], button: "View")
        XCTAssertTrue(ClickPlace.stillSays("View", numbered: true, at: second, was: was, now: was))
        XCTAssertFalse(ClickPlace.stillSays("View", numbered: true, at: second, was: was,
                                            now: screen(["Invoice 100", "Invoice 101", "Invoice 102"], button: "View")))
    }

    /// The text beside it is as old as the last picture, so another button with no row of its own is not clicked.
    func testAnOldPictureDoesNotProveTheRowBeforeThePress() {
        let bare = ClickPlace(frame: box, said: ["View"], row: [], beside: ["Birch report"], lines: ["View"])
        XCTAssertFalse(bare.provable(element: false))
        XCTAssertTrue(bare.provable(element: true))
        XCTAssertTrue(place(["Invoice for May"]).provable(element: false))
        XCTAssertTrue(ClickPlace(frame: nil, said: [], row: [], lines: ["View"]).provable(element: false))
    }

    func testTheRowOnTheScreenIsWhatIsLevelWithThePoint() {
        let lines = [("Delete", 700, 500), ("May", 300, 502), ("Invoice", 100, 501), ("June", 300, 540)].map {
            OCRLine(text: $0.0, confidence: 1, x: $0.1, y: $0.2, w: 60, h: 20)
        }
        XCTAssertEqual(ClickPlace.beside(VNCBatchPoint(x: 730, y: 512), lines: lines), ["Invoice", "May"])
    }

    // MARK: The words in a second picture

    private func screen(_ rows: [String], button: String? = nil) -> [OCRLine] {
        rows.enumerated().flatMap { index, name in
            [OCRLine(text: name, confidence: 1, x: 100, y: 100 + index * 100, w: 120, h: 30),
             OCRLine(text: button ?? "Open \(name)", confidence: 1, x: 300, y: 100 + index * 100, w: 160, h: 30)]
        }
    }
    private let second = VNCBatchPoint(x: 380, y: 215)

    /// A row that comes in while the first picture is read puts another button where the words were.
    func testWordsThatMovedMeanwhileAreNotClickedWhereTheyWere() {
        let was = screen(["Alpha", "Bravo"])
        XCTAssertTrue(ClickPlace.stillSays("Open Bravo", numbered: false, at: second, was: was, now: was))
        XCTAssertFalse(ClickPlace.stillSays("Open Bravo", numbered: false, at: second, was: was, now: screen(["New", "Alpha", "Bravo"])))
        XCTAssertFalse(ClickPlace.stillSays("Open Bravo", numbered: false, at: second, was: was, now: []))
        XCTAssertFalse(ClickPlace.stillSays("Open Bravo", numbered: false, at: second, was: was, now: screen(["Alpha", "Bravo Two"])))
    }

    func testButtonsAlikeAreToldApartByTheirRows() {
        let was = screen(["Alpha", "Bravo"], button: "Pick")
        XCTAssertTrue(ClickPlace.stillSays("Pick", numbered: true, at: second, was: was, now: was))
        XCTAssertFalse(ClickPlace.stillSays("Pick", numbered: true, at: second, was: was, now: screen(["New", "Alpha", "Bravo"], button: "Pick")))
        XCTAssertFalse(ClickPlace.stillSays("Pick", numbered: false, at: second, was: was, now: screen(["New", "Alpha"], button: "Pick")))
    }

    func testATimeShownOnHoverBesideTheWordsIsNoChange() {
        let was = screen(["Alpha", "Bravo"], button: "Pick")
        func now(_ text: String) -> [OCRLine] { was + [OCRLine(text: text, confidence: 1, x: 600, y: 200, w: 90, h: 30)] }
        XCTAssertTrue(ClickPlace.stillSays("Pick", numbered: true, at: second, was: was, now: now("2:31 PM")))
        XCTAssertFalse(ClickPlace.stillSays("Pick", numbered: true, at: second, was: was, now: now("Charlie")))
    }

    func testARunningTimeBesideTheWordsIsNoChange() {
        func player(_ time: String) -> [OCRLine] {
            [OCRLine(text: "Pause", confidence: 1, x: 300, y: 200, w: 160, h: 30),
             OCRLine(text: time, confidence: 1, x: 500, y: 200, w: 160, h: 30)]
        }
        XCTAssertTrue(ClickPlace.stillSays("pause", numbered: true, at: second, was: player("0:12 / 3:40"), now: player("0:15 / 3:40")))
    }
}
