import XCTest

@testable import VNCCore

final class DrawLocateTests: XCTestCase {
    private func line(_ text: String, x: Int, y: Int, w: Int, h: Int) -> OCRLine {
        OCRLine(text: text, confidence: 0.9, x: x, y: y, w: w, h: h)
    }

    func testRetinaPixelsBecomePointsFromTheDisplayCorner() {
        let found = DrawLocate.find("Save", in: [line("Save", x: 200, y: 100, w: 80, h: 30)],
                                    scale: 2, origin: CGPoint(x: -1440, y: 0))
        XCTAssertEqual(found, DrawLocate.Found(x: -1340, y: 50, w: 40, h: 15, count: 1))
    }

    func testAnExactLineWinsOverAWordInALongerLine() {
        let lines = [line("Save As", x: 0, y: 0, w: 70, h: 20), line("Save", x: 0, y: 40, w: 40, h: 20)]
        let found = DrawLocate.find("save", in: lines, scale: 1, origin: .zero)
        XCTAssertEqual(found?.y, 40)
        XCTAssertEqual(found?.count, 2)
    }

    func testNothingReadsSo() {
        XCTAssertNil(DrawLocate.find("Print", in: [line("Save", x: 0, y: 0, w: 4, h: 4)], scale: 2, origin: .zero))
    }

    func testReportIsOneJSONLine() {
        let report = DrawLocate.report(display: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                       found: [DrawLocate.Found(x: 1.25, y: 2, w: 3, h: 4, count: 1), nil])
        XCTAssertEqual(report, #"{"display":[0,0,1440,900],"found":[{"count":1,"h":4,"w":3,"x":1.3,"y":2},null],"lines":[]}"#)
    }

    /// Every line read goes too, in points, for the drawing's labels to keep off.
    func testReportHasTheLinesOfTextInPoints() {
        let report = DrawLocate.report(display: CGRect(x: -1440, y: 0, width: 1440, height: 900), found: [],
                                       lines: [line("Delete", x: 200, y: 100, w: 81, h: 30)], scale: 2,
                                       origin: CGPoint(x: -1440, y: 0))
        XCTAssertEqual(report, #"{"display":[-1440,0,1440,900],"found":[],"lines":[[-1340,50,40.5,15]]}"#)
    }

    func testEachPictureSaysItsDisplay() {
        XCTAssertEqual(DrawLocate.displayLine(CGRect(x: -1440, y: 0, width: 1440, height: 900)), "display -1440,0,1440,900")
    }

    func testQueriesAreAShortListOfShortText() {
        XCTAssertEqual(DrawLocate.queries(#"["Save","File"]"#), ["Save", "File"])
        XCTAssertNil(DrawLocate.queries(#"[""]"#))
        XCTAssertNil(DrawLocate.queries(#"{"a":1}"#))
        XCTAssertNil(DrawLocate.queries(String(repeating: #""a","#, count: 9).dropLast().description.wrappedInBrackets))
    }
}

private extension String {
    var wrappedInBrackets: String { "[\(self)]" }
}
