import CoreGraphics
import XCTest

@testable import VNCCore

final class WindowFramesTests: XCTestCase {
    private let one = CGRect(x: 0, y: 30, width: 800, height: 886)
    private let two = CGRect(x: 100, y: 100, width: 700, height: 500)

    func testRestoreBringsBackTheWindowMinimizedLast() {
        XCTAssertEqual(WindowFrames.toBringBack([one, two], lastAway: two, placed: true), 1)
        XCTAssertEqual(WindowFrames.toBringBack([nil, one], lastAway: one.offsetBy(dx: 1, dy: 0), placed: true), 1)
    }

    /// Placed after it, or back already by the user's own hand: the window in front goes back to its earlier place.
    func testRestoreMovesTheWindowInFrontWhenNoneWasMinimizedSince() {
        XCTAssertNil(WindowFrames.toBringBack([one], lastAway: nil, placed: true))
        XCTAssertNil(WindowFrames.toBringBack([one], lastAway: two, placed: true))
        XCTAssertNil(WindowFrames.toBringBack([], lastAway: two, placed: false))
    }

    func testRestoreTakesAMinimizedWindowWhenThereIsNoEarlierPlace() {
        XCTAssertEqual(WindowFrames.toBringBack([one], lastAway: nil, placed: false), 0)
    }

    func testOldPlacesAreDroppedButNotTheOneJustSaved() {
        var frames = Dictionary(uniqueKeysWithValues: (1...40).map { ("app \($0)", one) })
        XCTAssertEqual(WindowFrames.trimmed(frames, keeping: "app 7").count, 40)
        frames["now"] = two
        XCTAssertEqual(WindowFrames.trimmed(frames, keeping: "now"), ["now": two])
    }
}
