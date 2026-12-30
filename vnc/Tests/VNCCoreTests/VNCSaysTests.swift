import XCTest

@testable import VNCCore

final class VNCSaysTests: XCTestCase {
    private func word(_ text: String, _ x: Int, _ y: Int, _ w: Int, _ h: Int) -> OCRWord {
        OCRWord(text: text, confidence: 0.9, x: x, y: y, w: w, h: h)
    }

    private func line(
        _ text: String, x: Int, y: Int, w: Int, h: Int, words: [OCRWord] = []
    ) -> OCRLine {
        OCRLine(text: text, confidence: 0.9, x: x, y: y, w: w, h: h, words: words)
    }

    private func sortLine(x: Int, y: Int) -> OCRLine {
        let sortWord = word("Sort", x, y + 2, 40, 18)
        let ascendingWord = word("Ascending", x + 46, y + 2, 70, 18)
        return line(
            "Sort Ascending", x: x, y: y, w: 120, h: 22,
            words: [sortWord, ascendingWord])
    }

    func testNumberNames() {
        let digit = line("20 leaves", x: 1, y: 1, w: 100, h: 20)
        let word = line("Twenty leaves", x: 1, y: 31, w: 100, h: 20)
        XCTAssertEqual(VNCSays.places(query: "twenty leaves", in: [digit]).map(\.text), [digit.text])
        XCTAssertEqual(VNCSays.places(query: "20 leaves", in: [word]).map(\.text), [word.text])
        XCTAssertEqual(VNCSays.places(query: "20 leaves", in: [digit, word]).map(\.text), [digit.text])
        XCTAssertEqual(VNCSays.places(query: "twenty leaves", in: [digit, digit]).count, 2)
    }

    func testFoldedNumbersOnlyForSafeClicksAfterLiteralPunctuation() {
        func label(_ text: String, _ y: Int = 1) -> OCRLine {
            line(text, x: 1, y: y, w: 160, h: 20)
        }
        let danger = label("Delete 1 item")
        XCTAssertTrue(VNCSays.places(query: "one", in: [danger]).isEmpty)
        XCTAssertTrue(VNCSays.places(query: "one", in: [danger, label("1 note", 31)]).isEmpty)
        XCTAssertEqual(VNCSays.places(query: "one", in: [label("One."), label("1", 31)]).map(\.y), [1])
        let note = label("1 new note")
        XCTAssertEqual(VNCSays.places(query: "one new note", in: [note]).map(\.text), [note.text])
        XCTAssertTrue(VNCSays.matches(query: "one new note", in: [note]).isEmpty)
    }

    func testLongNumbers() {
        for (spoken, digits) in [("sixty-eight", "68"), ("a hundred and five", "105"), ("1,200", "1200"),
                                 ("nine hundred ninety nine", "999"), ("zero", "0")] {
            let safe = line("View \(digits) leaves", x: 1, y: 1, w: 160, h: 20)
            XCTAssertEqual(VNCSays.places(query: "view \(spoken) leaves", in: [safe]).count, 1)
            XCTAssertEqual(NamedTree.match("view \(spoken) leaves", safe.text), .exact)
            let risky = line("Delete \(digits) leaves", x: 1, y: 1, w: 160, h: 20)
            XCTAssertTrue(VNCSays.places(query: spoken, in: [risky]).isEmpty)
        }
    }

    func testExactLineMatchesWholeLine() {
        let target = sortLine(x: 100, y: 50)
        let matches = VNCSays.matches(query: "Sort Ascending", in: [target])
        XCTAssertEqual(matches.count, 1)
        guard let match = matches.first else { return XCTFail("expected a match") }
        XCTAssertTrue(match.exact)
        XCTAssertEqual(match.x, 100)
        XCTAssertEqual(match.y, 50)
        XCTAssertEqual(match.w, 120)
        XCTAssertEqual(match.h, 22)
        XCTAssertEqual(match.centerX, 160)
        XCTAssertEqual(match.centerY, 61)
    }

    func testWordsInsideALineClickTheMatchedWordsNotTheWholeLine() {
        let words = [
            word("Sort", 100, 52, 40, 18),
            word("Ascending", 146, 52, 70, 18),
            word("Ctrl", 230, 52, 28, 18),
            word("S", 264, 52, 10, 18),
        ]
        let target = line(
            "Sort Ascending   Ctrl+S", x: 100, y: 50, w: 180, h: 22, words: words)
        let matches = VNCSays.matches(query: "Sort Ascending", in: [target])
        XCTAssertEqual(matches.count, 1)
        guard let match = matches.first else { return XCTFail("expected a match") }
        XCTAssertFalse(match.exact)
        XCTAssertEqual(match.x, 100)
        XCTAssertEqual(match.y, 52)
        XCTAssertEqual(match.w, 116)
        XCTAssertEqual(match.h, 18)
        XCTAssertEqual(match.centerX, 158)
        XCTAssertEqualCenter(match, 158, 61)
        XCTAssertNotEqual(match.centerX, target.x + target.w / 2)
    }

    func testWholeWordsOnly() {
        let sorter = line("Sorter Ascending", x: 10, y: 10, w: 150, h: 20)
        XCTAssertTrue(VNCSays.matches(query: "Sort", in: [sorter]).isEmpty)
        let target = sortLine(x: 10, y: 10)
        let matches = VNCSays.matches(query: "Sort", in: [target])
        XCTAssertEqual(matches.count, 1)
        guard let match = matches.first else { return XCTFail("expected a match") }
        XCTAssertEqual(match.x, 10)
        XCTAssertEqual(match.w, 40)
    }

    func testCaseSpacingAndTrailingEllipsisAreIgnored() {
        let openLine = line("  Open…  ", x: 10, y: 20, w: 80, h: 20)
        XCTAssertEqual(VNCSays.matches(query: "open...", in: [openLine]).count, 1)
        XCTAssertEqual(VNCSays.matches(query: "OPEN", in: [openLine]).count, 1)

        let saveLine = line("Save   As...", x: 10, y: 60, w: 100, h: 20)
        let matches = VNCSays.matches(query: "save as…", in: [saveLine])
        XCTAssertEqual(matches.count, 1)
        guard let match = matches.first else { return XCTFail("expected a match") }
        XCTAssertTrue(match.exact)
    }

    func testSeveralMatchesWithoutAChangeAreAmbiguous() {
        let first = sortLine(x: 100, y: 50)
        let second = sortLine(x: 300, y: 150)
        let decision = VNCSays.choose(query: "Sort Ascending", current: [first, second], previous: [])
        guard case .ambiguous(let matches) = decision else {
            return XCTFail("expected ambiguous, got \(decision)")
        }
        XCTAssertEqual(matches.count, 2)
        XCTAssertEqual(matches[0].centerX, 160)
        XCTAssertEqual(matches[1].centerX, 360)

        let sameAgain = VNCSays.choose(
            query: "Sort Ascending", current: [first, second], previous: [first, second])
        guard case .ambiguous = sameAgain else {
            return XCTFail("expected ambiguous when nothing is new, got \(sameAgain)")
        }
    }

    /// Two search results with the same title, as OCR reads them: wrapped, and not quite in order.
    private let results = [
        ("2026 Mac mini desktop computer M6 chip,", 400, 602), ("with 10-core CPU and 16GB memory", 400, 630),
        ("Add to cart", 700, 702), ("2026 Mac mini desktop computer M6 chip,", 400, 200),
        ("with 10-core CPU and 16GB memory", 400, 228), ("Add to cart", 400, 700), ("Add to cart", 400, 300),
    ].map { OCRLine(text: $0.0, confidence: 1, x: $0.1, y: $0.2, w: $0.0.count * 10, h: 22) }

    func testPlacesAreCountedFromTheTopThenFromTheLeft() {
        let carts = VNCSays.places(query: "add to cart", in: results)
        XCTAssertEqual(carts.map { [$0.x, $0.y] }, [[400, 300], [400, 700], [700, 702]])
        XCTAssertEqual(VNCSays.pick(2, of: carts)?.y, 700)
        XCTAssertEqual(VNCSays.pick(-1, of: carts)?.x, 700)
        XCTAssertNil(VNCSays.pick(4, of: carts))
        XCTAssertNil(VNCSays.pick(-4, of: carts))
    }

    func testJoinedLabelCannotDropEitherEndOfThreeBoxes() {
        let boxes = ["Delete", "all", "forever"].enumerated().map {
            line($0.element, x: 60 * $0.offset, y: 20, w: 48, h: 12)
        }
        for query in ["Delete all", "all forever"] {
            XCTAssertTrue(VNCSays.adjacent(query, in: boxes) { _, _ in true }.isEmpty)
        }
        let pair = Array(boxes.prefix(2))
        XCTAssertEqual(VNCSays.adjacent("Delete all", in: pair) { _, _ in true }.count, 1)
        // The third overlaps by a pixel, stands off a little, or sits a little lower.
        for (x, y) in [(107, 20), (130, 20), (120, 26)] {
            let third = line("forever", x: x, y: y, w: 48, h: 12)
            XCTAssertTrue(VNCSays.adjacent("Delete all", in: pair + [third]) { _, _ in true }.isEmpty)
        }
        // A title above, or a text far along the row, is another one.
        for (x, y) in [(0, 6), (200, 20)] {
            let other = line("Title", x: x, y: y, w: 48, h: 14)
            XCTAssertEqual(VNCSays.adjacent("Delete all", in: pair + [other]) { _, _ in true }.count, 1)
        }
    }

    func testAdjacentLabelsCountAlongsideOrdinaryMatchesAndMustStillBeThere() {
        let query = "2:11 PM No additional text"
        let time = line("2:11 PM", x: 10, y: 20, w: 48, h: 12)
        let preview = line("No additional text", x: 66, y: 21, w: 105, h: 12)
        let split = [preview, time]
        let pairs = VNCSays.adjacent(query, in: split) { _, _ in true }
        let all = split + pairs + [line(query, x: 10, y: 70, w: 150, h: 12)]
        let places = VNCSays.places(query: query, in: all)
        XCTAssertEqual(places.count, 2)
        XCTAssertEqual(VNCSays.choose(matches: places, previous: []), .ambiguous(places))
        XCTAssertEqual(VNCSays.pick(1, of: places)?.centerX, 34)
        XCTAssertFalse(ClickPlace.stillSays(query, numbered: true, at: .init(x: 34, y: 26), was: all, now: split))
        XCTAssertTrue(VNCSays.adjacent(query, in: split) { _, _ in false }.isEmpty)
        let blocker = line("!", x: 60, y: 20, w: 4, h: 12)
        XCTAssertTrue(VNCSays.adjacent(query, in: split + [blocker]) { _, _ in true }.isEmpty)
        for (x, y) in [(66, 32), (100, 20), (40, 20)] {
            let other = line(preview.text, x: x, y: y, w: 105, h: 12)
            XCTAssertTrue(VNCSays.adjacent(query, in: [time, other]) { _, _ in true }.isEmpty)
        }
    }

    func testATitleWrappedOverLinesIsFoundOnItsFirstLine() {
        let whole = VNCSays.places(
            query: "2026 Mac mini desktop computer M6 chip, with 10-core CPU and 16GB memory", in: results)
        XCTAssertEqual(whole.map(\.y), [200, 602])
        XCTAssertTrue(whole.allSatisfy { $0.exact && $0.h == 22 })
        let part = VNCSays.places(query: "M6 chip, with 10-core", in: results)
        XCTAssertEqual(part.map(\.y), [200, 602])
        XCTAssertGreaterThan(part[0].x, 600, "on the words, not the middle of the line")
        XCTAssertFalse(part[0].exact)
        // The end of one result and the start of another are no title.
        XCTAssertTrue(VNCSays.places(query: "and 16GB memory Add to cart", in: results).isEmpty)
        // Nor are two short menu items.
        let menu = [line("Save As", x: 10, y: 10, w: 70, h: 20), line("Print", x: 10, y: 32, w: 50, h: 20)]
        XCTAssertTrue(VNCSays.places(query: "Save As Print", in: menu).isEmpty)
    }

    func testPunctuationCountsOnlyWhileSomethingReadsExactlySo() {
        XCTAssertEqual(VNCSays.places(query: "M6 chip", in: results).map(\.y), [200, 602])
        let both = results + [line("M6 chip", x: 10, y: 900, w: 70, h: 20)]
        XCTAssertEqual(VNCSays.places(query: "M6 chip", in: both).map(\.y), [900])
        XCTAssertTrue(VNCSays.places(query: "M6 chi", in: results).isEmpty)
    }

    func testOneNewOrChangedMatchWinsAgainstAnOldOne() {
        let old = sortLine(x: 100, y: 50)
        let menu = sortLine(x: 300, y: 150)
        let decision = VNCSays.choose(
            query: "Sort Ascending", current: [old, menu], previous: [old])
        guard case .found(let match) = decision else {
            return XCTFail("expected the new match, got \(decision)")
        }
        XCTAssertEqual(match.centerX, 360)
        XCTAssertEqual(match.centerY, 161)
    }

    func testExactLineBeatsAWordInsideALongerLine() {
        let button = line("Delete", x: 600, y: 880, w: 90, h: 30)
        let sentence = line(
            "delete this document immediately. You", x: 770, y: 470, w: 420, h: 28)
        let decision = VNCSays.choose(
            query: "Delete", current: [sentence, button], previous: [sentence, button])
        guard case .found(let match) = decision else {
            return XCTFail("expected the exact line, got \(decision)")
        }
        XCTAssertTrue(match.exact)
        XCTAssertEqual(match.centerX, 645)
        XCTAssertEqual(match.centerY, 895)
    }

    func testAnEllipsisInsideALineDoesNotHideAMenuItem() {
        let words = [
            word("Save", 100, 52, 40, 18), word("As...", 146, 52, 40, 18), word("Shift+Ctrl+S", 300, 52, 90, 18),
        ]
        let item = line("Save As... Shift+Ctrl+S", x: 100, y: 50, w: 290, h: 22, words: words)
        let matches = VNCSays.matches(query: "Save As", in: [item])
        XCTAssertEqual(matches.map(\.centerX), [143])
    }

    func testAWordWithoutABoxIsEstimatedFromItsPlaceInTheLine() {
        let menus = line("File Edit View", x: 0, y: 0, w: 140, h: 20, words: [word("Fi1e", 0, 0, 40, 20)])
        let match = VNCSays.matches(query: "View", in: [menus]).first
        XCTAssertEqual(match?.x, 100)
        XCTAssertEqual(match?.w, 40)
    }

    func testAmongNewMatchesTheExactOneWinsEvenWithAnOldExactOne() {
        let old = line("Copy", x: 10, y: 10, w: 40, h: 20)
        let item = line("Copy", x: 200, y: 50, w: 40, h: 20)
        let special = line(
            "Copy Special", x: 200, y: 80, w: 100, h: 20,
            words: [word("Copy", 200, 80, 40, 20), word("Special", 246, 80, 54, 20)])
        let decision = VNCSays.choose(query: "Copy", current: [old, item, special], previous: [old])
        guard case .found(let match) = decision else { return XCTFail("\(decision)") }
        XCTAssertEqual(match.y, 50)
    }

    func testNoneWhenNothingMatches() {
        let target = sortLine(x: 100, y: 50)
        XCTAssertEqual(VNCSays.choose(query: "Export", current: [target], previous: []), .none)
        XCTAssertEqual(VNCSays.choose(query: "Sort", current: [], previous: []), .none)
        XCTAssertTrue(VNCSays.matches(query: "   ", in: [target]).isEmpty)
    }

    private func XCTAssertEqualCenter(
        _ match: VNCSaysMatch, _ x: Int, _ y: Int, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(match.centerX, x, file: file, line: line)
        XCTAssertEqual(match.centerY, y, file: file, line: line)
    }
}
