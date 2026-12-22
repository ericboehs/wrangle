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
