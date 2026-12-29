import XCTest

@testable import VNCCore

final class ClickEffectTests: XCTestCase {
    private func screen(_ marks: [Framebuffer.Rect] = [], colour: UInt32 = 0xFF00_0000) -> Framebuffer {
        var frame = Framebuffer(width: 400, height: 300)
        frame.putImage(x: 0, y: 0, width: 400, height: 300, pixels: Array(repeating: 0xFFFF_FFFF, count: 120_000))
        for mark in marks {
            frame.putImage(
                x: mark.x, y: mark.y, width: mark.width, height: mark.height,
                pixels: Array(repeating: colour, count: mark.width * mark.height))
        }
        return frame
    }

    private func changed(_ after: Framebuffer, x: Int = 100, y: Int = 200) -> Bool {
        ClickEffect.changed(before: screen(), after: after, x: x, y: y, ignoringTop: 24)
    }

    func testPreparedRowReadsAgainForCaretButNotTinyColourChanges() {
        let mark = Framebuffer.Rect(x: 40, y: 40, width: 1, height: 18)
        let ink = screen().cropped(to: mark)
        XCTAssertTrue(ClickEffect.reuse(ink, in: screen([mark], colour: 0xFFFE_FFFF), strip: mark))
        XCTAssertFalse(ClickEffect.reuse(ink, in: screen([mark]), strip: mark))
    }

    func testOnlyAnObservedReactionShortensTheResultWait() {
        XCTAssertEqual(ClickEffect.resultDelay(effect: true), 0.15)
        XCTAssertEqual(ClickEffect.resultDelay(effect: false), 0.4)
        XCTAssertEqual(ClickEffect.resultDelay(effect: nil), 0.4)
    }

    func testCaretMustReturnToAReadPictureOrBeReadAgain() async throws {
        let first = screen()
        let known = screen([.init(x: 40, y: 40, width: 1, height: 18)])
        let thin = screen([.init(x: 41, y: 40, width: 1, height: 18)])
        for returned in [first, known] {
            var captures = 0
            let strip = try await ClickEffect.strip(thin, known: known, first: first, width: 4) {
                captures += 1
                return returned
            }
            // Never "same": the wait was long enough for anything else to change.
            XCTAssertTrue(strip.hasReturned)
            XCTAssertEqual(captures, 1)
        }
        let same = try await ClickEffect.strip(known, known: known, first: first, width: 4) {
            XCTFail("nothing to wait for"); return first
        }
        XCTAssertTrue(same.isSame)
        let late = try await ClickEffect.strip(thin, known: known, first: first, width: 4, patience: .zero) {
            XCTFail("past deadline"); return first
        }
        XCTAssertEqual(late.toRead?.pixels, thin.pixels)
    }

    func testWordsThatSwapBackAreNoCaret() async throws {
        let first = screen()
        for box in [Framebuffer.Rect(x: 40, y: 40, width: 5, height: 18), .init(x: 40, y: 40, width: 60, height: 18)] {
            let strip = try await ClickEffect.strip(screen([box]), known: first, first: first, width: 4) {
                XCTFail("waited for it"); return first
            }
            XCTAssertEqual(strip.toRead?.pixels, screen([box]).pixels)
        }
    }

    func testTheSamePictureIsNoChange() {
        XCTAssertFalse(changed(screen()))
        XCTAssertFalse(changed(screen([.init(x: 90, y: 190, width: 30, height: 20)], colour: 0xFFFA_FAFA)))
    }

    func testACursorCountsOnlyNearTheClick() {
        XCTAssertTrue(changed(screen([.init(x: 105, y: 195, width: 1, height: 14)])))
        XCTAssertFalse(changed(screen([.init(x: 300, y: 80, width: 2, height: 14)])))
    }

    func testAnythingWiderCountsAnywhere() {
        XCTAssertTrue(changed(screen([.init(x: 300, y: 80, width: 40, height: 10)])))
    }

    func testABoxWithNothingDrawnInItIsBlank() {
        let box = CGRect(x: 80, y: 180, width: 60, height: 24)
        XCTAssertTrue(ClickEffect.isBlank(box, in: screen()))
        XCTAssertFalse(ClickEffect.isBlank(box, in: screen([.init(x: 100, y: 188, width: 1, height: 8)])))
        XCTAssertFalse(ClickEffect.isBlank(box, in: screen([.init(x: 100, y: 188, width: 9, height: 9)], colour: 0xFFE8_E8E8)))
        // A cover larger than the button, and its edges beside it.
        XCTAssertTrue(ClickEffect.isBlank(box, in: screen([.init(x: 60, y: 170, width: 120, height: 50)], colour: 0xFF80_8080)))
        XCTAssertTrue(ClickEffect.isBlank(CGRect(x: 900, y: 10, width: 60, height: 24), in: screen()))
        XCTAssertTrue(ClickEffect.isBlank(.null, in: screen()))
    }

    func testOnlyWhatChangesOutsideTheControlCounts() {
        func outside(_ after: Framebuffer) -> Bool {
            ClickEffect.changed(before: screen(), after: after, outside: CGRect(x: 80, y: 180, width: 60, height: 24))
        }
        XCTAssertFalse(outside(screen()))
        XCTAssertFalse(outside(screen([.init(x: 74, y: 174, width: 72, height: 36)])))
        XCTAssertFalse(outside(screen([.init(x: 300, y: 80, width: 2, height: 14)])))
        XCTAssertTrue(outside(screen([.init(x: 80, y: 214, width: 30, height: 10)])))
        XCTAssertTrue(outside(Framebuffer(width: 200, height: 300)))
    }

    func testTheMenuBarCountsOnlyForAClickInIt() {
        let clock = screen([.init(x: 340, y: 6, width: 40, height: 10)])
        XCTAssertFalse(changed(clock))
        XCTAssertTrue(changed(clock, x: 20, y: 10))
    }

    func testANewScreenSizeIsAChange() {
        XCTAssertTrue(changed(Framebuffer(width: 200, height: 300)))
    }

    /// Runs watch() over a list of pictures: those before the click, then those after it, the last for good.
    private func watch(before: [Framebuffer], after: [Framebuffer], elsewhere: Bool = false) async throws -> (Bool?, Int) {
        var queue = before
        var clicks = 0
        let result = try await ClickEffect.watch(
            x: 100, y: 200,
            look: { queue.count > 1 ? queue.removeFirst() : queue[0] },
            click: { clicks += 1; queue = after },
            elsewhere: { elsewhere })
        return (result, clicks)
    }

    /// The picture taken right before the button is the one to compare with, and tells whether the screen stood still.
    func testTheLastPictureBeforeTheButtonIsEnough() async throws {
        let dialog = screen([.init(x: 200, y: 100, width: 80, height: 60)])
        func watch(_ last: (Framebuffer, Framebuffer)?, after: [Framebuffer]) async throws -> Bool? {
            var queue = after
            return try await ClickEffect.watchFromLastLook(
                x: 100, y: 200, look: { queue.count > 1 ? queue.removeFirst() : queue[0] },
                click: { last.map { (picture: $0.0, previous: $0.1) } })
        }
        let opened = try await watch((screen(), screen()), after: [screen(), dialog])
        XCTAssertEqual(opened, true)
        let nothing = try await watch((screen(), screen()), after: [screen()])
        XCTAssertEqual(nothing, false)
        // It moved by itself, or there is no picture: nothing can be said.
        let moving = try await watch((dialog, screen()), after: [dialog])
        XCTAssertNil(moving)
        let blind = try await watch(nil, after: [dialog])
        XCTAssertNil(blind)
    }

    func testWhatHappensAfterTheClickDecides() async throws {
        let dialog = screen([.init(x: 200, y: 100, width: 80, height: 60)])
        let late = try await watch(before: [screen()], after: [screen(), screen(), dialog])
        XCTAssertEqual(late.0, true)
        let nothing = try await watch(before: [screen()], after: [screen()])
        XCTAssertEqual(nothing.0, false)
        XCTAssertEqual(nothing.1, 1)
        let panel = try await watch(before: [screen()], after: [screen()], elsewhere: true)
        XCTAssertEqual(panel.0, true)
    }

    func testWhatLightsUpUnderThePointerIsNotTheClicksDoing() async throws {
        let lit = screen([.init(x: 80, y: 190, width: 60, height: 20)])
        let result = try await watch(before: [screen(), lit, lit], after: [lit])
        XCTAssertEqual(result.0, false)
    }

    func testAScreenThatMovesByItselfSaysNothing() async throws {
        let film = (0..<8).map { screen([.init(x: 200 + $0 * 10, y: 60, width: 30, height: 30)]) }
        let result = try await watch(before: film, after: [film[7]])
        XCTAssertNil(result.0)
        XCTAssertEqual(result.1, 1)
    }
}
