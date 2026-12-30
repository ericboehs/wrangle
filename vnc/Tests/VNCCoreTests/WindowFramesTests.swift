import CoreGraphics
import XCTest

@testable import VNCCore

final class WindowFramesTests: XCTestCase {
    private let one = CGRect(x: 0, y: 30, width: 800, height: 886)
    private let two = CGRect(x: 100, y: 100, width: 700, height: 500)

    func testUndoNeedsTheSameWindowAndExactFinalFrame() {
        let move = WindowUndo.Move(pid: 12, number: 9, before: one, after: two)
        XCTAssertTrue(move.matches(pid: 12, number: 9, frame: two))
        XCTAssertFalse(move.matches(pid: 12, number: 8, frame: two))
        XCTAssertFalse(move.matches(pid: 12, number: 9, frame: two.offsetBy(dx: 1, dy: 0)))
    }

    func testTwoRecentPlacementsWithNoInterveningInputFormOneLayout() {
        var undo = WindowUndo(front: 1)
        let saved = Date()
        undo.moves.append(.init(pid: 12, number: 9, before: one, after: two))
        XCTAssertTrue(undo.canContinue(saved: saved, now: saved.addingTimeInterval(30), lastInput: .distantPast))
        XCTAssertFalse(undo.canContinue(saved: saved, now: saved.addingTimeInterval(31), lastInput: .distantPast))
        XCTAssertFalse(undo.canContinue(saved: saved, now: saved.addingTimeInterval(2), lastInput: saved.addingTimeInterval(1)))
        undo.moves.append(.init(pid: 13, number: 10, before: two, after: one))
        XCTAssertFalse(undo.canContinue(saved: saved, now: saved.addingTimeInterval(2), lastInput: .distantPast))
    }

    func testFinderCanLackALaunchDateAtLogin() {
        let undo = WindowUndo(front: 20, bundle: "com.apple.finder")
        XCTAssertTrue(undo.sameFront(bundle: "com.apple.finder", launched: nil))
        XCTAssertFalse(undo.sameFront(bundle: "other", launched: nil))
        XCTAssertFalse(undo.sameFront(bundle: "com.apple.finder", launched: .distantFuture))
        XCTAssertFalse(WindowUndo(front: 20).sameFront(bundle: "com.apple.finder", launched: nil))
    }

    func testContinuingPlacementDoesNotClearUndoBeforeMoving() throws {
        let text = try macSource()
        XCTAssertTrue(text.contains("parts.first != .undoPlacement, undo.moves.isEmpty { try WindowUndo.clear() }"))
    }

    private func macSource() throws -> String {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/wrangle-vnc/ThisMac.swift")
        return try String(contentsOf: source, encoding: .utf8)
    }

    func testPreparedClickInvalidatesUndoBeforeSendingInput() throws {
        let text = try macSource()
        XCTAssertTrue(text.contains("checkOnly = false\n        try WindowUndo.clear()"))
    }

    func testOnlyOneKnownSettingsPageAndNeverFromTheAgent() throws {
        let page = #"[{"action":"settings","to":"display"}]"#
        XCTAssertEqual(try LocalBatch.parse(page), [.settings(.display)])
        XCTAssertThrowsError(try LocalBatch.parse(page, guarded: true))
        XCTAssertThrowsError(try LocalBatch.parse(page.replacingOccurrences(of: "display", with: "other")))
    }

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
