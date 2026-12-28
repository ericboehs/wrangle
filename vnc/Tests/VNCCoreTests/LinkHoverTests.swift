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
        let neighbour = OCRLine(text: "290 points", confidence: 1, x: 0, y: 6, w: 9, h: 10)
        XCTAssertFalse(reuse(.unread, [neighbour]))
        XCTAssertTrue(LinkHover.canReuse(.unread, query: "290", was: was, now: [neighbour], address: url,
                                         strict: false, box: box, scale: 2, cropX: 12, before: strip(), after: lined))
        XCTAssertFalse(reuse(.risky, now))
        XCTAssertFalse(reuse(.otherWords, now))
    }

    func testNumberAddressMustSurviveUntilPinning() throws {
        let other = url.appendingPathComponent("other")
        XCTAssertThrowsError(try LinkHover.numberAddress(first: url, pin: nil, current: nil))
        XCTAssertThrowsError(try LinkHover.numberAddress(first: url, pin: nil, current: other))
        XCTAssertThrowsError(try LinkHover.numberAddress(first: url, pin: .init(other), current: url))
        XCTAssertNil(try LinkHover.numberAddress(first: nil, pin: .init(url), current: nil))
    }

    func testNumberInNestedMarkupGoesOnWithoutTheException() throws {
        XCTAssertNil(try LinkHover.numberAddress(first: url, pin: nil, current: url))
    }

    func testSafariCommentCountAfterUnboxedSeparator() throws {
        let link = CGRect(x: 176, y: 70, width: 130, height: 22)
        let words = [("cow", 0, 37), ("4", 39, 16), ("hours", 58, 58), ("ago", 118, 40),
                     ("82", 173, 29), ("comments", 205, 103)].map {
            OCRWord(text: $0.0, confidence: 1, x: $0.1, y: 73, w: $0.2, h: 21)
        }
        var line = OCRLine(text: "cow 4 hours ago | 82 comments", confidence: 1, x: 0, y: 71, w: 308, h: 24, words: words)
        func read() -> [String]? {
            NamesFirst.text(of: [line], on: link, slack: 6, linkNumber: "82")?.map(\.text)
        }
        XCTAssertNil(NamesFirst.text(of: [line], on: link, slack: 6))
        XCTAssertEqual(read(), ["82 comments"])
        var before = Framebuffer(width: 900, height: 162)
        for x in [597, 609, 630] { before.set(x: x, y: 80, color: 0x828282) }
        let crop = before.cropped(to: .init(x: 418, y: 0, width: 482, height: 162))
        func doubts(_ numbered: Bool) -> NamesDecline? {
            NamesFirst.doubts("82", lines: [line], picture: crop, box: link, scale: 2, wordless: false,
                              numberedLink: numbered)
        }
        XCTAssertEqual(doubts(false), .unread)
        XCTAssertNil(doubts(true))
        var after = before
        for x in 595...722 { for y in 90...91 { after.set(x: x, y: y, color: 0x828282) } }
        let old = OCRLine(text: "82 comments", confidence: 1, x: 176, y: 74, w: 132, h: 18)
        func reuse() -> Bool {
            LinkHover.canReuse(.unread, query: "82", was: [old], now: [line], address: url, strict: false,
                               box: link.offsetBy(dx: 418, dy: 0), scale: 2, cropX: 418, before: before, after: after)
        }
        XCTAssertTrue(reuse())
        after.set(x: 36, y: 80, color: 0xffffff)
        XCTAssertFalse(reuse())
        // A tooltip outside the crop or a row highlight rules out reusing boxes.
        // The fresh reading still has the unboxed separator.
        let address = try LinkHover.numberAddress(first: url, pin: .init(url), current: nil)
        for highlight in [false, true] {
            var lit = after
            if highlight {
                for x in 0..<lit.width { lit.set(x: x, y: 100, color: 0xddeeff) }
            }
            let fresh = lit.cropped(to: .init(x: 418, y: 0, width: 482, height: 162))
            XCTAssertNil(NamesFirst.doubts("82", lines: [line], picture: fresh, box: link, scale: 2, wordless: false,
                numberedLink: address.map { LinkHover.safe([line.text], address: $0, strict: false) } ?? false))
        }
        line.text = "cow 4 hours ago Delete 82 comments"
        XCTAssertNil(read())
        line.text = "cow 4 hours ago | 82 comments"
        line.words[3].w = 60
        XCTAssertNil(read())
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

    func testOnlyReuseDemandsExactGeometryAndRow() {
        let old = ClickPlace(frame: box, said: ["Garden notes"], row: ["Garden"], lines: [], role: "AXLink")
        var bold = old, lifted = old, timed = old, ticking = old
        bold.frame?.size.width += 6
        lifted.frame = box.offsetBy(dx: 0, dy: -4)
        timed.row.append("12:45")
        ticking.row.append("12:46")
        for (first, next) in [(old, bold), (old, lifted), (old, timed), (timed, old), (timed, ticking)] {
            let pin = LinkHover.Pin(url)
            XCTAssertTrue(next.hovered(from: first, element: true, at: CGPoint(x: 30, y: 11)))
            XCTAssertTrue(pin.accepts(first, next, element: true, now: url))
            XCTAssertFalse(pin.accepts(first, next, element: true, now: url.appendingPathComponent("other")))
            pin.reused = true
            XCTAssertFalse(pin.accepts(first, next, element: true, now: url))
        }
    }

    func testRowHighlightAndCaretCannotBorrowWordsButCanUseFreshReading() {
        let hit = ClickPlace(frame: box, said: ["Garden notes"], row: [], lines: [], role: "AXLink")
        for width in [1, 72] {
            var changed = strip()
            changed.putImage(x: 0, y: 10, width: width, height: 1, pixels: Array(repeating: 0xffff00, count: width))
            XCTAssertFalse(LinkHover.decoration(box, scale: 2, before: strip(), after: changed))
            XCTAssertTrue(LinkHover.Pin(url).accepts(hit, hit, element: true, now: url))
        }
    }

    func testRejectsUniquePixelDrawingAndMergedChipColours() {
        var a = Framebuffer(width: 72, height: 24), b = a
        for y in 3..<19 {
            for x in 11..<50 {
                let colour = UInt32(y * 72 + x)
                a.set(x: x, y: y, color: colour)
                b.set(x: x, y: y, color: 0xffffff - colour)
            }
        }
        XCTAssertFalse(LinkHover.decoration(box, scale: 2, before: a, after: b))
        var chip = strip(0xffffff)
        for y in 6..<16 { chip.set(x: 12, y: y, color: 0xffff00) }
        XCTAssertFalse(LinkHover.decoration(box, scale: 2, before: chip, after: strip(0x222222)))
    }

    func testDescenderAndSkipInkOnlyBesideUnchangedInk() {
        var plain = strip()
        plain.set(x: 26, y: 17, color: 0x828282)
        for gap in [0, 2] {
            var lined = strip(underline: true)
            for x in (26 - gap)...(26 + gap) where x != 26 { lined.set(x: x, y: 17, color: 0xff000000) }
            XCTAssertTrue(LinkHover.decoration(box, scale: 2, before: plain, after: lined))
            XCTAssertTrue(LinkHover.decoration(box, scale: 2, before: lined, after: plain))
            lined.set(x: 38, y: 17, color: 0xff000000)
            XCTAssertFalse(LinkHover.decoration(box, scale: 2, before: plain, after: lined))
        }
    }

    func testNeverForStrictOrRiskyWords() {
        XCTAssertTrue(LinkHover.safe(["290 comments"], address: url, strict: false))
        XCTAssertFalse(LinkHover.safe(["290 comments"], address: url, strict: true))
        XCTAssertFalse(LinkHover.safe(["Delete account"], address: url, strict: false))
        XCTAssertFalse(LinkHover.safe(["290 comments"], address: url.appendingPathComponent("delete"), strict: false))
    }
}
