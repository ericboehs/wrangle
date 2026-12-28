import XCTest
@testable import VNCCore

final class LinkHoverTests: XCTestCase {
    private let box = CGRect(x: 10, y: 3, width: 40, height: 16)
    private let url = URL(string: "https://example.org/comments/290")!

    private func strip(_ ink: UInt32 = 0x828282, underline: Bool = false) -> Framebuffer {
        var picture = Framebuffer(width: 72, height: 24)
        for x in stride(from: 12, to: 49, by: 4) {
            for y in 6..<16 { picture.set(x: x, y: y, color: ink) }
        }
        if underline {
            for x in 11..<49 { for y in 17..<19 { picture.set(x: x, y: y, color: ink) } }
        }
        return picture
    }

    func testSameNumberButVisionExtendsItsBoxIntoThePreviousColumn() {
        func line(_ left: Int) -> OCRLine {
            let words = [OCRWord(text: "290", confidence: 1, x: left, y: 6, w: 23 - left, h: 10),
                         OCRWord(text: "comments", confidence: 1, x: 24, y: 6, w: 25, h: 10)]
            return OCRLine(text: "290 comments", confidence: 1, x: left, y: 6, w: 49 - left, h: 10, words: words)
        }
        let was = [line(12)], now = [line(0)], lined = strip(underline: true)
        XCTAssertNil(NamesFirst.doubts("290", lines: was, picture: strip(), box: box, scale: 1, wordless: false))
        let doubt = NamesFirst.doubts("290", lines: now, picture: lined, box: box, scale: 1, wordless: false)
        XCTAssertEqual(doubt, .unread)
        func reuse(_ why: NamesDecline, _ fresh: [OCRLine]) -> Bool {
            LinkHover.canReuse(why, query: "290", was: was, now: fresh, address: url, strict: false,
                               box: box, scale: 2, before: strip(), after: lined)
        }
        XCTAssertTrue(reuse(.unread, now))
        XCTAssertFalse(reuse(.unread, []))
        XCTAssertFalse(reuse(.risky, now))
        XCTAssertFalse(reuse(.otherWords, now))
    }

    func testUnderlineEitherWayAndGlyphColour() {
        let lined = strip(underline: true)
        XCTAssertTrue(LinkHover.decoration(box, scale: 2, before: strip(), after: lined))
        XCTAssertTrue(LinkHover.decoration(box, scale: 2, before: lined, after: strip()))
        XCTAssertTrue(LinkHover.decoration(box, scale: 2, before: strip(), after: strip(0x55aaff)))
    }

    func testChangedInkEvenWithUnderline() {
        for (x, y) in [(2, 8), (20, 2), (12, 7), (13, 15), (20, 16)] {
            var after = strip(underline: true)
            after.set(x: x, y: y, color: 0xffffff)
            XCTAssertFalse(LinkHover.decoration(box, scale: 2, before: strip(), after: after))
        }
        var tooltip = strip()
        tooltip.putImage(x: 18, y: 7, width: 22, height: 9, pixels: Array(repeating: 0xffffffff, count: 198))
        XCTAssertFalse(LinkHover.decoration(box, scale: 2, before: strip(), after: tooltip))
        XCTAssertFalse(LinkHover.decoration(box, scale: 2, before: strip(), after: Framebuffer(width: 72, height: 24)))
    }

    func testRequiresExactHitLinkAndRow() {
        let first = ClickPlace(frame: box, said: ["290 comments"], row: ["First"], lines: [], role: "AXStaticText")
        func same(_ hit: ClickPlace) -> Bool { LinkHover.same(first, hit, element: true, address: url, now: url) }
        XCTAssertTrue(same(first))
        XCTAssertFalse(LinkHover.same(first, first, element: false, address: url, now: url))
        XCTAssertFalse(LinkHover.same(first, first, element: true, address: url, now: nil))
        XCTAssertFalse(LinkHover.same(first, first, element: true, address: url, now: url.appendingPathComponent("other")))
        var hit = first
        hit.frame = box.offsetBy(dx: 0, dy: 1)
        XCTAssertFalse(same(hit))
        hit = first
        hit.role = "AXButton"
        XCTAssertFalse(same(hit))
        hit = first
        hit.said = ["291 comments"]
        XCTAssertFalse(same(hit))
        hit = first
        hit.row = ["Second"]
        XCTAssertFalse(same(hit))
    }

    func testNeverForStrictOrRiskyWords() {
        XCTAssertTrue(LinkHover.safe(["290 comments"], address: url, strict: false))
        XCTAssertFalse(LinkHover.safe(["290 comments"], address: url, strict: true))
        XCTAssertFalse(LinkHover.safe(["Delete account"], address: url, strict: false))
        XCTAssertFalse(LinkHover.safe(["290 comments"], address: url.appendingPathComponent("delete"), strict: false))
    }
}
