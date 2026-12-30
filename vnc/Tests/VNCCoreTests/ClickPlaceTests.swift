import CoreGraphics
import XCTest

@testable import VNCCore

final class ClickPlaceTests: XCTestCase {
    private let box = CGRect(x: 700, y: 500, width: 60, height: 24)
    private let point = CGPoint(x: 730, y: 512)
    private func place(_ row: [String], frame: CGRect? = nil, said: [String] = ["Delete"], lines: [String] = ["Delete"]) -> ClickPlace {
        ClickPlace(frame: frame ?? box, said: said, row: row, lines: lines)
    }

    func testRowLabelIgnoresOnlySurroundingMovement() {
        let first = ClickPlace(frame: box, said: ["Blue River"], row: ["Busy"], lines: ["Blue River"], role: "AXStaticText")
        var now = first
        now.row = ["Waiting"]
        XCTAssertTrue(now.unchangedLabel("Blue River", from: first, element: true, refused: nil))
        XCTAssertFalse(now.unchangedLabel("Blue River", from: first, element: false, refused: nil))
        XCTAssertFalse(now.unchangedLabel("River", from: first, element: true, refused: nil))
        now.frame = box.offsetBy(dx: 0, dy: 1)
        XCTAssertFalse(now.unchangedLabel("Blue River", from: first, element: true, refused: nil))
        now = first
        now.said = ["Delete"]
        XCTAssertFalse(now.unchangedLabel("Delete", from: now, element: true, refused: nil))
        XCTAssertFalse(now.unchangedLabel("Blue River", from: first, element: true, refused: nil))
    }

    func testCoverArrivingDuringLastLookStopsThePress() async throws {
        enum Stop: Error { case changed }
        var owner: pid_t?
        do {
            _ = try await ClickPlace.confirmed(owner: owner, sure: { owner = 42; return true },
                                               ownerNow: { owner }, changed: Stop.changed)
            XCTFail("accepted another owner")
        } catch Stop.changed {}
    }

    func testWebVetoRecognizesTypographyFragmentsAndPlaceholdersButNotCovers() {
        var hit = ClickPlace(frame: box, said: ["Sam’s non‑stop"], row: [], lines: [], role: "AXStaticText")
        XCTAssertTrue(hit.reachesWebText("Sam's non-stop"))
        hit.said = ["Sam's non-stop"]
        XCTAssertTrue(hit.reachesWebText("Sam’s non‑stop"))
        hit.said = ["Billing"]
        XCTAssertTrue(hit.reachesWebText("Billing details") { ["Billing details"] })
        // Words of two labels are no label.
        XCTAssertFalse(hit.reachesWebText("Billing details") { ["Billing", "details"] })
        hit.role = "AXTextField"
        hit.said = []
        XCTAssertTrue(hit.reachesWebText("Find notes", placeholder: "Find notes"))
        hit.role = "AXGroup"
        XCTAssertFalse(hit.reachesWebText("Billing") { ["Billing"] })
        hit.role = "AXButton"
        hit.said = ["Delete"]
        XCTAssertFalse(hit.reachesWebText("Billing") { ["Billing"] })
    }

    func testWordsVisibleThroughAWebCoverDoNotAuthorizeTheHit() {
        var hit = ClickPlace(frame: box, said: ["Billing and licensing"], row: [], lines: ["Billing"], role: "AXLink")
        XCTAssertTrue(hit.reachesWebText("billing"))
        hit.role = "AXWebArea"
        XCTAssertFalse(hit.reachesWebText("billing"))
        hit.role = "AXGroup"
        hit.said = []
        XCTAssertFalse(hit.reachesWebText("billing"))
        hit.said = ["Delete"]
        XCTAssertFalse(hit.reachesWebText("billing"))
        hit.frame = nil
        XCTAssertFalse(hit.reachesWebText("Delete"))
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
        // Also when the point is given: a card that grows on all sides by a little, and shows a time.
        let middle = CGPoint(x: box.midX, y: box.midY)
        XCTAssertTrue(place(["Invoice for May", "2:31 PM"], frame: box.insetBy(dx: -2, dy: -1))
            .hovered(from: first, element: true, at: middle))
    }

    func testBoldHoverNeedsTheSameHitWordsAndRowAtThePoint() {
        let label = ["Billing and licensing"]
        let first = ClickPlace(frame: CGRect(x: 700, y: 500, width: 140, height: 24), said: label,
                               row: ["Account 1"], beside: ["Emails"], lines: label, role: "AXStaticText")
        var bold = first
        bold.frame?.size.width += 12
        XCTAssertFalse(bold.same(as: first, element: true)) // Before the mouse arrives, still exact.
        XCTAssertTrue(bold.hovered(from: first, element: true, at: point))
        XCTAssertTrue(first.hovered(from: bold, element: true, at: point))
        XCTAssertTrue(bold.provable(element: true))
        XCTAssertFalse(bold.hovered(from: first, element: false, at: point))
        XCTAssertFalse(bold.hovered(from: first, element: true))
        XCTAssertFalse(first.hovered(from: bold, element: true, at: CGPoint(x: 845, y: 512)))
        func refuses(_ change: (inout ClickPlace) -> Void, line: UInt = #line) {
            var now = bold
            change(&now)
            XCTAssertFalse(now.hovered(from: first, element: true, at: point), line: line)
        }
        refuses { $0.role = nil }
        refuses { $0.role = "AXButton" }
        refuses { $0.said = ["Billing plans"] }
        refuses { $0.lines = ["Other words"] }
        refuses { $0.row = ["Account 2"] }
        refuses { $0.beside = ["Settings"] }
        refuses { $0.frame = nil }
        refuses { $0.frame?.origin.y += 8 }
        refuses { $0.frame?.origin.y -= 8 }
        refuses { $0.frame?.origin.x += 6 }
        refuses { $0.frame?.size.width += 5 } // Cannot accumulate small changes before button down.
        var silent = first
        silent.said = []
        bold.said = []
        XCTAssertFalse(bold.hovered(from: silent, element: true, at: point))
        silent.frame?.size.width = 60
        bold.frame?.size.width = 70
        silent.said = label
        bold.said = label
        XCTAssertFalse(bold.hovered(from: silent, element: true, at: point))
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

    /// Rows that differ only in a time, in a list that moved while the first picture was read.
    func testAnotherTimeIsAnotherRowWhereSeveralAreAlike() {
        let was = screen(["Book 9:00", "Book 10:00"], button: "View")
        let now = screen(["Book 8:00", "Book 9:00", "Book 10:00"], button: "View")
        XCTAssertTrue(ClickPlace.several("View", was))
        for numbered in [true, false] {
            XCTAssertTrue(ClickPlace.stillSays("View", numbered: numbered, at: second, was: was, now: was))
            XCTAssertFalse(ClickPlace.stillSays("View", numbered: numbered, at: second, was: was, now: now))
        }
        // Read as one line with its button.
        func joined(_ rows: [String]) -> [OCRLine] {
            rows.enumerated().map { OCRLine(text: "\($0.element) View", confidence: 1, x: 100, y: 100 + $0.offset * 100, w: 360, h: 30) }
        }
        let at = VNCBatchPoint(x: 430, y: 215)
        XCTAssertTrue(ClickPlace.stillSays("View", numbered: true, at: at, was: joined(["Book 9:00", "Book 10:00"]), now: joined(["Book 9:00", "Book 10:00"])))
        XCTAssertFalse(ClickPlace.stillSays("View", numbered: true, at: at, was: joined(["Book 9:00", "Book 10:00"]), now: joined(["Book 8:00", "Book 9:00"])))
    }

    func testAReusedElementIsNoProofWhereSeveralAreAlike() {
        func row(_ name: String, read: Bool) -> ClickPlace {
            ClickPlace(frame: box, said: ["View"], row: read ? [name] : [], beside: [name], lines: ["View"])
        }
        for read in [true, false] {
            for (one, other) in [("Invoice 101", "Invoice 102"), ("Book 9:00", "Book 10:00"), ("C++", "C#"), ("$5", "€5"),
                                 ("Build 🔴", "Build 🟢"), ("Cedar", "Birch"), ("Vote +1", "Vote -1")]
            {
                XCTAssertFalse(row(one, read: read).same(as: row(other, read: read), element: true, alike: true), one)
                XCTAssertFalse(row(one, read: read).hovered(from: row(other, read: read), element: true, alike: true), one)
                XCTAssertTrue(row(one, read: read).hovered(from: row(one, read: read), element: true, alike: true), one)
            }
            XCTAssertTrue(row("May 2:31 PM", read: read).hovered(from: row("May", read: read), element: true, alike: true))
            XCTAssertFalse(row("May 2:31 PM", read: read).same(as: row("May", read: read), element: false, alike: true))
        }
    }

    func testSymbolsTellRowsApart() {
        for (one, other) in [("C++", "C#"), ("$5", "€5"), ("Build 🔴", "Build 🟢")] {
            let was = screen(["Alpha", one], button: "View")
            XCTAssertTrue(ClickPlace.stillSays("View", numbered: true, at: second, was: was, now: was))
            XCTAssertFalse(ClickPlace.stillSays("View", numbered: true, at: second, was: was, now: screen(["Alpha", other], button: "View")))
        }
    }

    /// The only button of its kind, on the newest row.
    func testASingleButtonThatCameToAnotherRowIsNotClicked() {
        func reply(_ beside: [String]) -> [OCRLine] {
            [OCRLine(text: "Reply", confidence: 1, x: 300, y: 200, w: 160, h: 30),
             OCRLine(text: "Inbox", confidence: 1, x: 5, y: 200, w: 40, h: 30)]
                + beside.enumerated().map { OCRLine(text: $0.element, confidence: 1, x: 100 + 400 * $0.offset, y: 200, w: 120, h: 30) }
        }
        func still(_ was: [String], _ now: [String]) -> Bool {
            ClickPlace.stillSays("Reply", numbered: false, at: second, was: reply(was), now: reply(now))
        }
        XCTAssertFalse(still(["Ann"], ["Zoe"]))
        XCTAssertTrue(still(["Ann"], ["Ann"]))
        XCTAssertTrue(still(["45 % done"], ["46 % done"]))
        XCTAssertTrue(still(["Ann"], ["Ann", "Archive"]))
        XCTAssertTrue(still(["Ann", "Yesterday"], ["Ann"]))
        let joined = { (name: String) in [OCRLine(text: "\(name) Reply", confidence: 1, x: 100, y: 200, w: 360, h: 30)] }
        let at = VNCBatchPoint(x: 430, y: 215)
        XCTAssertFalse(ClickPlace.stillSays("Reply", numbered: false, at: at, was: joined("Ann"), now: joined("Zoe")))
        XCTAssertTrue(ClickPlace.stillSays("Reply", numbered: false, at: at, was: joined("Ann"), now: joined("Ann")))
    }

    // MARK: The strip level with the point

    private func strip(_ texts: [(String, Int)]) -> [OCRLine] {
        texts.map { OCRLine(text: $0.0, confidence: 1, x: $0.1, y: 25, w: 160, h: 30) }
    }
    private let middle = VNCBatchPoint(x: 380, y: 40)

    func testUniqueRequiresTheWordsUnderThePointerAndNowhereElse() {
        XCTAssertNotNil(ClickPlace.unique("View", at: middle, in: strip([("View", 300)])))
        XCTAssertNil(ClickPlace.unique("View", at: middle, in: strip([("View", 100)])))
        XCTAssertNil(ClickPlace.unique("View", at: middle, in: strip([("View", 100), ("View", 300)])))
        XCTAssertNil(ClickPlace.unique("View", at: middle, in: []))
    }

    func testCaptionComparisonNeverBorrowsWordsFromThePreview() {
        let video = CGRect(x: 0, y: 0, width: 260, height: 80)
        func agrees(_ old: [(String, Int)], _ new: [(String, Int)]) -> Bool {
            ClickPlace.sameCaption("View", at: middle, outside: video, was: strip(old), now: strip(new))
        }
        let row = [("Intro", 100), ("View", 300), ("Alice", 600)]
        XCTAssertTrue(agrees(row, [("Film", 100), ("View", 300), ("Alice", 600)]))
        XCTAssertFalse(agrees(row, [("Film", 101), ("View", 300), ("Alice", 600)]))
        XCTAssertFalse(agrees(row, [("Film", 100), ("View", 300), ("Bob", 600)]))
        XCTAssertFalse(agrees(row, [("View", 100), ("Delete", 300), ("Alice", 600)]))
        XCTAssertFalse(agrees(row, [("View", 100), ("View", 300), ("Alice", 600)]))
    }

    func testAllChangedPixelsMustFitInsideThePreview() {
        let before = Framebuffer(width: 500, height: 80)
        var now = before
        now.set(x: 20, y: 5, color: 0xFF0000)
        now.set(x: 95, y: 70, color: 0x00FF00)
        XCTAssertEqual(ClickEffect.differences(before, now), .init(x: 20, y: 5, width: 76, height: 66))
        now.set(x: 300, y: 40, color: 0x000009)
        XCTAssertEqual(ClickEffect.differences(before, now), .init(x: 20, y: 5, width: 281, height: 66))
        XCTAssertNil(ClickEffect.differences(before, before))
        XCTAssertNil(ClickEffect.differences(before, Framebuffer(width: 1, height: 1)))
    }

    func testTheStripTellsRowsApartWithoutAccessibility() {
        func still(_ query: String?, alike: Bool, _ was: String, _ now: String) -> Bool {
            ClickPlace.stillLevel(query, alike: alike, at: middle, was: strip([(was, 100), ("View", 300)]), now: strip([(now, 100), ("View", 300)]))
        }
        // The strip shows one row, so that there are several is known from the whole picture.
        for (one, other) in [("Invoice 101", "Invoice 102"), ("Book 9:00", "Book 10:00"), ("C++", "C#"), ("Cedar", "Birch")] {
            XCTAssertFalse(still("View", alike: true, one, other), one)
            XCTAssertTrue(still("View", alike: true, one, one), one)
        }
        XCTAssertTrue(still("View", alike: true, "May", "May 2:31 PM"))
        XCTAssertFalse(still("View", alike: false, "Cedar", "Birch"))
        XCTAssertFalse(still(nil, alike: false, "Cedar", "Birch"))
        XCTAssertTrue(still("View", alike: false, "45 % done", "46 % done"))
        XCTAssertTrue(still(nil, alike: false, "45 % done", "46 % done"))
        // The words themselves went away, or are a title that goes on below the strip.
        XCTAssertFalse(ClickPlace.stillLevel("View", alike: false, at: middle, was: strip([("View", 300)]), now: strip([])))
        XCTAssertTrue(ClickPlace.stillLevel("The quiet island nobody locks", alike: false, at: middle, was: strip([("The quiet island", 300)]), now: strip([("The quiet island", 300)])))
        XCTAssertFalse(ClickPlace.stillLevel("The quiet island nobody locks", alike: false, at: middle, was: strip([("The quiet island", 300)]), now: strip([("Another story", 300)])))
    }

    func testClockMayTickBesideTheSameUniqueHitButNotDistinguishRepeatedRows() {
        let was = strip([("0:12", 100), ("Pause", 300)])
        let now = strip([("0:13", 100), ("Pause", 300)])
        XCTAssertFalse(ClickPlace.stillLevel("Pause", alike: true, at: middle, was: was, now: now))
        XCTAssertTrue(ClickPlace.stillLevel("Pause", alike: true, at: middle, was: was, now: now, uniqueHit: true))
        XCTAssertFalse(ClickPlace.stillLevel("Pause", alike: true, at: middle, was: was,
            now: strip([("Delete", 100), ("Pause", 300)]), uniqueHit: true))
    }

    func testAPlayersTimeReadWithItsButtonIsNoChange() {
        func joined(_ text: String) -> [OCRLine] { [OCRLine(text: text, confidence: 1, x: 300, y: 25, w: 560, h: 30)] }
        let now = joined("Pause 0:12 / 3:40")
        XCTAssertTrue(ClickPlace.stillLevel("pause", alike: false, at: middle, was: strip([("Pause", 300)]), now: now))
        XCTAssertTrue(ClickPlace.stillLevel("pause", alike: false, at: middle, was: now, now: joined("Pause 0:13 / 3:40")))
    }

    func testTheStripHoldsItsLinesWholeOnWholePoints() throws {
        let lines = screen(["Alpha", "Bravo"])
        let area = try XCTUnwrap(ClickPlace.strip(second, lines: lines, width: 801, height: 1000, step: 2))
        XCTAssertEqual(area, Framebuffer.Rect(x: 0, y: 160, width: 801, height: 110))
        XCTAssertEqual(ClickPlace.strip(VNCBatchPoint(x: 5, y: 5), lines: [], width: 800, height: 600, step: 2)?.y, 0)
        XCTAssertNil(ClickPlace.strip(VNCBatchPoint(x: 5, y: 900), lines: [], width: 800, height: 600, step: 2))
    }

    func testPicturesAlike() {
        let one = Framebuffer(width: 4, height: 2)
        var other = one
        XCTAssertTrue(ClickEffect.alike(one, other))
        other.set(x: 1, y: 1, color: 0x040404)
        XCTAssertTrue(ClickEffect.alike(one, other))
        other.set(x: 1, y: 1, color: 0x400000)
        XCTAssertFalse(ClickEffect.alike(one, other))
        XCTAssertFalse(ClickEffect.alike(one, Framebuffer(width: 2, height: 4)))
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

    func testAnAddressManyLinksShareSaysNothingOfWhereOneLeads() {
        let page = URL(string: "https://www.youtube.com/results?search_query=batteries#top")
        func leads(_ url: String) -> Bool { ClickPlace.leads(URL(string: url)!, from: page) }
        XCTAssertTrue(leads("https://www.youtube.com/watch?v=abc"))
        XCTAssertFalse(leads("https://www.youtube.com/results?search_query=batteries#"))
        XCTAssertFalse(leads("https://www.youtube.com/results?search_query=batteries"))
        XCTAssertFalse(leads("javascript:void(0)"))
        XCTAssertFalse(ClickPlace.leads(URL(string: "https://www.youtube.com/watch?v=abc")!, from: nil))
    }
}
