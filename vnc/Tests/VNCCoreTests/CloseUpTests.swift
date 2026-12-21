import XCTest

@testable import VNCCore

final class CloseUpTests: XCTestCase {
    func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> ObservedBox {
        ObservedBox(ref: 7, kind: .text, text: "captcha", confidence: 0.9, x: x, y: y, w: w, h: h)
    }

    func testRefRectIsPaddedAndClippedToTheScreen() {
        let inside = CloseUp.rect(for: box(100, 200, 300, 80), width: 3200, height: 2000)
        XCTAssertEqual(inside, Framebuffer.Rect(x: 84, y: 184, width: 332, height: 112))

        let corner = CloseUp.rect(for: box(3150, 1980, 100, 50), width: 3200, height: 2000)
        XCTAssertEqual(corner, Framebuffer.Rect(x: 3134, y: 1964, width: 66, height: 36))
    }

    func testRefRectOffTheScreenIsNil() {
        XCTAssertNil(CloseUp.rect(for: box(4000, 100, 50, 50), width: 3200, height: 2000))
    }

    func testSmallCropsAreEnlargedUpToTheCap() {
        // A 332 px wide CAPTCHA box: 1400/332 is about 4.2, capped at 4.
        XCTAssertEqual(CloseUp.scale(width: 332, height: 112), 4)
        // A 700 px crop doubles.
        XCTAssertEqual(CloseUp.scale(width: 700, height: 300), 2)
        XCTAssertEqual(CloseUp.scaledWidth(700, scale: 2), 1400)
    }

    func testLargeCropsAreNotShrunk() {
        XCTAssertEqual(CloseUp.scale(width: 3200, height: 2000), 1)
    }

    func testAnExplicitScaleIsClamped() {
        XCTAssertEqual(CloseUp.scale(width: 300, height: 100, requested: 2.5), 2.5)
        XCTAssertEqual(CloseUp.scale(width: 300, height: 100, requested: 9), 4)
        XCTAssertEqual(CloseUp.scale(width: 300, height: 100, requested: 0.2), 1)
    }
}
