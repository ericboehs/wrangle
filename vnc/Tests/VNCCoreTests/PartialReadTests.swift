import XCTest

@testable import VNCCore

/// Synthetic pictures: a line of text is a box of one colour on white, and what it says is its colour.
final class PartialReadTests: XCTestCase {
    private typealias Rect = Framebuffer.Rect
    private let width = 600, height = 800

    private func screen(_ boxes: [(Rect, UInt32)]) -> Framebuffer {
        var frame = Framebuffer(width: width, height: height)
        frame.putImage(x: 0, y: 0, width: width, height: height, pixels: Array(repeating: 0xFFFF_FFFF, count: width * height))
        for (box, colour) in boxes {
            frame.putImage(x: box.x, y: box.y, width: box.width, height: box.height,
                           pixels: Array(repeating: colour, count: box.width * box.height))
        }
        return frame
    }

    /// Finds every box, from the top. One cut by the picture's edge reads as a box of what is left.
    private func read(_ frame: Framebuffer) -> [OCRLine] {
        var found: [OCRLine] = []
        for y in 0..<frame.height {
            var x = 0
            while x < frame.width {
                let colour = frame.pixels[y * frame.width + x]
                if colour == 0xFFFF_FFFF { x += 1; continue }
                if let known = found.first(where: { ($0.x..<$0.x + $0.w).contains(x) && ($0.y..<$0.y + $0.h).contains(y) }) {
                    x = known.x + known.w
                    continue
                }
                var (w, h) = (1, 1)
                while frame.pixel(x: x + w, y: y) == colour { w += 1 }
                while frame.pixel(x: x, y: y + h) == colour { h += 1 }
                let text = String(colour, radix: 16)
                found.append(OCRLine(text: text, confidence: 1, x: x, y: y, w: w, h: h,
                                     words: [OCRWord(text: text, confidence: 1, x: x, y: y, w: w, h: h)]))
                x += w
            }
        }
        return found
    }

    private func partial(_ old: Framebuffer, _ new: Framebuffer) -> (lines: [OCRLine]?, bands: [Rect])? {
        guard let plan = PartialRead.plan(old, lines: read(old), new: new, step: 1) else { return nil }
        return (PartialRead.join(plan, read: plan.bands.map { read(new.cropped(to: $0)) }), plan.bands)
    }

    /// 15 rows of 20 pixels, one every 50.
    private var rows: [(Rect, UInt32)] {
        (0..<15).map { (Rect(x: 20, y: 20 + $0 * 50, width: 200, height: 20), 0xFF00_1000 + UInt32($0)) }
    }

    private func check(_ after: [(Rect, UInt32)], from before: [(Rect, UInt32)]? = nil, line: UInt = #line) throws {
        let new = screen(after)
        let result = try XCTUnwrap(partial(screen(before ?? rows), new), line: line)
        XCTAssertEqual(result.lines, read(new), line: line)
        XCTAssertLessThan(result.bands.reduce(0) { $0 + $1.height }, height / 2, line: line)
    }

    func testTheSamePictureNeedsNoReading() throws {
        let plan = try XCTUnwrap(PartialRead.plan(screen(rows), lines: read(screen(rows)), new: screen(rows), step: 2))
        XCTAssertEqual(plan.bands, [])
        XCTAssertEqual(PartialRead.join(plan, read: []), read(screen(rows)))
    }

    func testAHoverIsReadAnewAndTheRestKept() throws {
        var after = rows
        after[6].1 = 0xFFAA_0000
        try check(after)
        let bands = try XCTUnwrap(partial(screen(rows), screen(after))).bands
        XCTAssertEqual(bands.count, 1)
        XCTAssertEqual(bands[0], Rect(x: 0, y: 296, width: width, height: 68))
    }

    func testOnePixelAtTheEdgeOfALineCounts() throws {
        for (x, y) in [(20, 320), (219, 320), (20, 339), (219, 339), (220, 330), (100, 340), (100, 319)] {
            let old = screen(rows)
            var new = old
            new.set(x: x, y: y, color: 0x0012_3456)
            let plan = try XCTUnwrap(PartialRead.plan(old, lines: read(old), new: new, step: 1))
            let band = try XCTUnwrap(plan.bands.first)
            XCTAssertTrue(band.y <= 320 && band.y + band.height >= 340, "\(x),\(y)")
            XCTAssertFalse(plan.kept.contains { $0.line.y == 320 }, "\(x),\(y)")
            XCTAssertEqual(plan.kept.count, 14)
        }
    }

    /// The difference is one a hash of samples or a tolerance would miss.
    func testTheSmallestChangeOfOnePixelCounts() throws {
        let old = screen(rows)
        var new = old
        new.set(x: 501, y: 333, color: 0xFFFF_FFFE)
        let plan = try XCTUnwrap(PartialRead.plan(old, lines: read(old), new: new, step: 1))
        XCTAssertFalse(plan.kept.contains { $0.line.y == 320 })
    }

    func testALineThatVanishesIsGone() throws {
        var after = rows
        after.remove(at: 6)
        try check(after)
        try check(Array(rows.dropFirst()))
        try check(Array(rows.dropLast()))
    }

    func testANewLineAndOneThatMovesAreFound() throws {
        try check(rows + [(Rect(x: 300, y: 330, width: 100, height: 20), 0xFF00_00AA)])
        var after = rows
        after[6].0.y += 9
        try check(after)
        after[6].0.y += 30
        try check(after.filter { $0.0.y != after[7].0.y })
    }

    func testLinesLevelWithEachOtherGoTogether() throws {
        // The one on the right reaches further down than the one that changed.
        let before = rows + [(Rect(x: 300, y: 325, width: 100, height: 40), 0xFF00_00AA)]
        var after = before
        after[6].1 = 0xFFAA_0000
        try check(after, from: before)
    }

    func testTwoChangesFarApartAreTwoBandsAndCloseOnesAreOne() throws {
        var after = rows
        after[2].1 = 0xFFAA_0000
        after[12].1 = 0xFFAA_0000
        try check(after)
        XCTAssertEqual(partial(screen(rows), screen(after))?.bands.count, 2)
        after = rows
        after[2].1 = 0xFFAA_0000
        after[3].1 = 0xFFAA_0000
        try check(after)
        XCTAssertEqual(partial(screen(rows), screen(after))?.bands.count, 1)
    }

    func testMuchChangedOrAnotherSizeIsReadWhole() {
        XCTAssertNil(partial(screen(rows), screen(rows.map { ($0.0, $0.1 + 0x100) })))
        XCTAssertNil(PartialRead.plan(screen(rows), lines: [], new: Framebuffer(width: width, height: 10), step: 1))
        var after = rows
        for index in [1, 4, 7, 10] { after[index].1 = 0xFFAA_0000 }
        XCTAssertNil(partial(screen(rows), screen(after)))
    }

    /// Text that was there but not known, such as large faint type: the band would hold only a part of it.
    func testALineTheBandCutsMeansReadingItAll() throws {
        let tall = (Rect(x: 300, y: 250, width: 40, height: 200), UInt32(0xFF00_00AA))
        let old = screen(rows + [tall])
        var after = rows + [tall]
        after[6].1 = 0xFFAA_0000
        let new = screen(after)
        let known = read(old).filter { $0.h < 200 }
        let plan = try XCTUnwrap(PartialRead.plan(old, lines: known, new: new, step: 1))
        XCTAssertNil(PartialRead.join(plan, read: plan.bands.map { read(new.cropped(to: $0)) }))
    }

    /// What was joined is a base for the next picture: a small change after another does not leave an old line.
    func testReadingOnFromAJoinedResult() throws {
        let first = screen(rows)
        var second = rows
        second[6].1 = 0xFFAA_0000
        var third = second
        third.remove(at: 6)
        third[6].1 = 0xFFBB_0000
        let lines = try XCTUnwrap(partial(first, screen(second))?.lines)
        let plan = try XCTUnwrap(PartialRead.plan(screen(second), lines: lines, new: screen(third), step: 1))
        XCTAssertEqual(PartialRead.join(plan, read: plan.bands.map { read(screen(third).cropped(to: $0)) }), read(screen(third)))
    }
}
