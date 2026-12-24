import Foundation
import XCTest

@testable import VNCCore

final class VNCBatchTests: XCTestCase {
    private func json(_ list: [[String: Any]]) throws -> String {
        try jsonAny(list)
    }

    private func jsonAny(_ list: [Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: list)
        return String(data: data, encoding: .utf8)!
    }

    private func state(width: Int = 200, height: Int = 100) -> ObserveState {
        ObserveState(
            endpoint: "127.0.0.1:5900", width: width, height: height, state: "abc", timestamp: "now",
            refs: [
                ObservedBox(ref: 1, text: "File", confidence: 0.9, x: 20, y: 20, w: 60, h: 20),
                ObservedBox(ref: 2, text: "Sort", confidence: 0.9, x: 100, y: 60, w: 60, h: 20),
                ObservedBox(ref: 3, kind: .icon, text: "icon", confidence: 0.9, x: 10, y: 70, w: 20, h: 20),
            ], pointerX: 5, pointerY: 6)
    }

    func testParsesEveryActionAndOptionalFields() throws {
        let batch = try json([
            ["action": "click", "ref": 2, "button": "right", "count": 2, "wait": 0.5],
            ["action": "type", "text": "Hi 🥚"],
            ["action": "key", "key": "cmd+return"],
            ["action": "scroll", "x": 10, "y": 20, "dy": -2, "dx": 1],
            ["action": "drag", "from_ref": 1, "to_ref": 3],
        ])
        let steps = try VNCBatch.parse(batch, asciiOnly: false)
        XCTAssertEqual(steps.count, 5)
        XCTAssertEqual(steps[0].action, .click(target: .ref(2), button: 4, count: 2))
        XCTAssertEqual(steps[0].wait, 0.5)
        XCTAssertEqual(steps[1].action, .type(text: "Hi 🥚", runs: [.keys([0x48, 0x69, 0x20]), .paste("🥚")]))
        XCTAssertEqual(steps[2].action, .key(combo: "cmd+return", keysyms: [Keysyms.meta, Keysyms.return]))
        XCTAssertEqual(steps[3].action, .scroll(target: .point(10, 20), dy: -2, dx: 1))
        XCTAssertEqual(steps[4].action, .drag(from: .ref(1), to: .ref(3)))
        XCTAssertTrue(steps[4].usesRef)
        XCTAssertEqual(steps[4].refs, [1, 3])
    }

    func testDefaultsMatchTheSingleCommands() throws {
        let batch = try json([
            ["action": "click", "x": 3, "y": 4],
            ["action": "scroll", "ref": 1],
            ["action": "drag", "from_x": 1, "from_y": 2, "to_x": 3, "to_y": 4],
        ])
        let steps = try VNCBatch.parse(batch, asciiOnly: true)
        XCTAssertEqual(steps[0].action, .click(target: .point(3, 4), button: 1, count: 1))
        XCTAssertEqual(steps[1].action, .scroll(target: .ref(1), dy: 1, dx: 0))
        XCTAssertEqual(steps[2].action, .drag(from: .point(1, 2), to: .point(3, 4)))
    }

    func testAsciiOnlyPastesLatin1LikeTheMacSetting() throws {
        let batch = try json([["action": "type", "text": "aé"]])
        XCTAssertEqual(
            try VNCBatch.parse(batch, asciiOnly: true)[0].action,
            .type(text: "aé", runs: [.keys([0x61]), .paste("é")]))
        XCTAssertEqual(
            try VNCBatch.parse(batch, asciiOnly: false)[0].action,
            .type(text: "aé", runs: [.keys([0x61, 0xE9])]))
    }

    func testParsesSaysClickAndScrollButNotDrag() throws {
        let batch = try json([
            ["action": "click", "says": "Sort Ascending", "button": "right", "count": 2],
            ["action": "scroll", "says": "Sidebar", "dy": -1],
        ])
        let steps = try VNCBatch.parse(batch, asciiOnly: false)
        XCTAssertEqual(
            steps[0].action,
            .click(target: .says("Sort Ascending"), button: 4, count: 2))
        XCTAssertEqual(steps[1].action, .scroll(target: .says("Sidebar"), dy: -1, dx: 0))
        XCTAssertFalse(steps[0].usesRef)
        XCTAssertFalse(steps[1].usesRef)
    }

    func testSaysMustBeTheOnlyTargetAndNotEmpty() throws {
        let invalid: [[String: Any]] = [
            ["action": "click", "says": "Sort", "ref": 1],
            ["action": "click", "says": "Sort", "x": 1, "y": 2],
            ["action": "click", "says": "   "],
            ["action": "click", "says": 4],
            ["action": "scroll", "says": "Sort", "x": 1, "y": 2],
            ["action": "drag", "from_ref": 1, "to_ref": 2, "says": "Sort"],
            ["action": "drag", "from_x": 1, "from_y": 2, "to_x": 3, "to_y": 4, "says": "Sort"],
        ]
        for (index, step) in invalid.enumerated() {
            XCTAssertThrowsError(
                try VNCBatch.parse(try json([step]), asciiOnly: false), "case \(index)"
            ) { error in
                XCTAssertTrue(error is VNCUsageError, "case \(index): \(error)")
            }
        }
    }

    func testWholeBatchIsRejectedForBadShapeOrFields() throws {
        let invalid: [[String: Any]] = [
            ["action": "jump", "ref": 1],
            ["action": "click", "ref": 1, "bogus": true],
            ["action": "click"],
            ["action": "click", "ref": 1, "x": 2, "y": 3],
            ["action": "click", "x": 2],
            ["action": "click", "ref": 1, "button": "back"],
            ["action": "click", "ref": 1, "count": 0],
            ["action": "click", "ref": 1, "count": "2"],
            ["action": "type"],
            ["action": "type", "text": "a\u{1}b"],
            ["action": "key"],
            ["action": "key", "key": "ctrl+shift"],
            ["action": "key", "key": "t+return"],
            ["action": "scroll"],
            ["action": "scroll", "ref": 1, "dy": 1.5],
            ["action": "scroll", "ref": 1, "dy": "1"],
            ["action": "drag"],
            ["action": "drag", "from_ref": 1],
            ["action": "drag", "from_ref": 1, "to_ref": 2, "from_x": 1, "from_y": 2, "to_x": 3, "to_y": 4],
            ["action": "drag", "from_x": 1, "from_y": 2, "to_x": 3],
            ["action": "click", "ref": 1, "wait": 6],
            ["action": "click", "ref": 1, "wait": -1],
            ["action": "click", "ref": 1, "wait": "0.2"],
            ["action": "click", "ref": true],
        ]
        for (index, step) in invalid.enumerated() {
            XCTAssertThrowsError(try VNCBatch.parse(try json([step]), asciiOnly: false), "case \(index)") { error in
                XCTAssertTrue(error is VNCUsageError, "case \(index): \(error)")
            }
        }
        XCTAssertThrowsError(try VNCBatch.parse("not json", asciiOnly: false))
        XCTAssertThrowsError(try VNCBatch.parse("{}", asciiOnly: false))
        XCTAssertThrowsError(try VNCBatch.parse("[]", asciiOnly: false))
        let tooMany = Array(repeating: ["action": "key", "key": "Escape"], count: 17)
        XCTAssertThrowsError(try VNCBatch.parse(try json(tooMany), asciiOnly: false))
        XCTAssertThrowsError(
            try VNCBatch.parse(
                try jsonAny([["action": "key", "key": "Escape"], 1]), asciiOnly: false))
    }

    func testValidationChecksRefsSizeAndPointsBeforeSending() throws {
        let steps = try VNCBatch.parse(
            try json([["action": "click", "ref": 1], ["action": "click", "x": 10, "y": 10]]), asciiOnly: false)
        XCTAssertNoThrow(
            try VNCBatchValidator.validate(steps, state: state(), width: 200, height: 100, endpoint: "e"))

        let missingRef = try VNCBatch.parse(
            try json([["action": "click", "ref": 9]]), asciiOnly: false)
        XCTAssertThrowsError(
            try VNCBatchValidator.validate(missingRef, state: state(), width: 200, height: 100, endpoint: "e")
        ) { error in
            XCTAssertEqual(error as? VNCStateError, .outOfRange(9, 3))
        }

        XCTAssertThrowsError(
            try VNCBatchValidator.validate(steps, state: nil, width: 200, height: 100, endpoint: "e")
        ) { error in
            XCTAssertEqual(error as? VNCStateError, .noState("e"))
        }

        XCTAssertThrowsError(
            try VNCBatchValidator.validate(steps, state: state(), width: 100, height: 100, endpoint: "e")
        ) { error in
            guard case .sizeChanged? = error as? VNCStateError else {
                return XCTFail("expected sizeChanged, got \\(error)")
            }
        }

        let offScreen = try VNCBatch.parse(
            try json([["action": "click", "ref": 1], ["action": "click", "x": 200, "y": 10]]), asciiOnly: false)
        XCTAssertThrowsError(
            try VNCBatchValidator.validate(offScreen, state: state(), width: 200, height: 100, endpoint: "e")
        ) { error in
            XCTAssertTrue((error as? VNCUsageError)?.message.contains("outside the 200x100 framebuffer") == true)
        }

        let noRefs = try VNCBatch.parse(
            try json([["action": "type", "text": "hi"]]), asciiOnly: false)
        XCTAssertNoThrow(
            try VNCBatchValidator.validate(noRefs, state: nil, width: 200, height: 100, endpoint: "e"))
    }

    // MARK: - ScreenChange

    private func screen() -> Framebuffer {
        var frame = Framebuffer(width: 200, height: 100)
        for y in 0..<100 { for x in 0..<200 { frame.set(x: x, y: y, color: 0xFFFFFF) } }
        return frame
    }

    private func drawText(_ frame: inout Framebuffer, x: Int, y: Int, color: UInt32 = 0x000000) {
        for column in 0..<8 {
            let px = x + column * 6
            for py in y..<(y + 12) {
                frame.set(x: px, y: py, color: color)
                frame.set(x: px + 2, y: py, color: color)
            }
        }
    }

    private func box() -> ObservedBox {
        ObservedBox(ref: 1, text: "File", confidence: 0.9, x: 20, y: 20, w: 60, h: 20)
    }

    func testIdenticalFramesAndSmallTransientsDoNotCountAsMaterial() {
        var before = screen()
        drawText(&before, x: 24, y: 24)
        XCTAssertFalse(ScreenChange.materiallyChanged(before: before, after: before, box: box()))

        var cursor = before
        for y in 24..<36 { cursor.set(x: 78, y: y, color: 0x000000) }
        XCTAssertFalse(ScreenChange.materiallyChanged(before: before, after: cursor, box: box()))

        var pointer = before
        for y in 26..<38 { for x in 65..<77 { pointer.set(x: x, y: y, color: 0x000000) } }
        XCTAssertFalse(ScreenChange.materiallyChanged(before: before, after: pointer, box: box()))

        // Hover highlight: same glyph edges, different background and text colours.
        var hover = screen()
        for y in 0..<100 { for x in 0..<200 { hover.set(x: x, y: y, color: 0x2A6FDB) } }
        drawText(&hover, x: 24, y: 24, color: 0xFFFFFF)
        XCTAssertFalse(ScreenChange.materiallyChanged(before: before, after: hover, box: box()))
    }

    func testOverlayScrollAndBlankCoverCountAsMaterial() {
        var before = screen()
        drawText(&before, x: 24, y: 24)

        var menu = screen()
        drawText(&menu, x: 24, y: 24, color: 0x000000)
        for y in 20..<44 { for x in 20..<88 { menu.set(x: x, y: y, color: 0xEEEEEE) } }
        drawText(&menu, x: 30, y: 26, color: 0x000000)
        drawText(&menu, x: 36, y: 36, color: 0x000000)
        XCTAssertTrue(ScreenChange.materiallyChanged(before: before, after: menu, box: box()))

        var scrolled = screen()
        drawText(&scrolled, x: 24, y: 34)
        XCTAssertTrue(ScreenChange.materiallyChanged(before: before, after: scrolled, box: box()))

        var blank = screen()
        for y in 10..<50 { for x in 10..<100 { blank.set(x: x, y: y, color: 0x808080) } }
        XCTAssertTrue(ScreenChange.materiallyChanged(before: before, after: blank, box: box()))
    }

    // MARK: - report

    func testStepLinesAndBatchLineAreShortAndHideLongText() throws {
        let saved = state()
        let steps = try VNCBatch.parse(
            try json([
                ["action": "click", "ref": 1],
                ["action": "type", "text": String(repeating: "secret-", count: 20)],
                ["action": "click", "ref": 2],
                ["action": "key", "key": "Escape"],
            ]), asciiOnly: false)
        XCTAssertEqual(
            VNCBatchReport.stepLine(number: 1, step: steps[0], state: saved, stopped: false),
            "step 1 click \"File\" ok")
        let typed = VNCBatchReport.stepLine(number: 2, step: steps[1], state: saved, stopped: false)
        XCTAssertTrue(typed.hasPrefix("step 2 type \"secret-secret-"))
        XCTAssertTrue(typed.contains("…"))
        XCTAssertLessThan(typed.count, 70)
        XCTAssertFalse(typed.contains(String(repeating: "secret-", count: 20)))
        XCTAssertEqual(
            VNCBatchReport.stepLine(number: 3, step: steps[2], state: saved, stopped: true),
            "step 3 click \"Sort\" STOPPED: the screen changed there; look again")
        XCTAssertEqual(VNCBatchReport.batchLine(completed: 2, total: 4), "batch   2 of 4 done")

        let saysStep = try VNCBatch.parse(
            try json([["action": "click", "says": "Sort Ascending"]]), asciiOnly: false)[0]
        let point = VNCBatchPoint(x: 212, y: 340)
        XCTAssertEqual(
            VNCBatchReport.stepLine(
                number: 2, step: saysStep, state: saved, stopped: false, point: point),
            "step 2 click \"Sort Ascending\" at 212,340 ok")
        let stoppedLine = VNCBatchReport.stepLine(
            number: 2, step: saysStep, state: saved, stopped: true,
            reason: "STOPPED: nothing on the screen says \"Sort Ascending\"")
        XCTAssertEqual(
            stoppedLine,
            "step 2 click \"Sort Ascending\" STOPPED: nothing on the screen says \"Sort Ascending\"")
    }

    // MARK: - runner ordering and stopping

    func testRunnerSendsStepsInOrderAndReportsEach() async throws {
        let saved = state()
        let steps = try VNCBatch.parse(
            try json([
                ["action": "click", "ref": 1],
                ["action": "type", "text": "hi"],
                ["action": "click", "ref": 2],
                ["action": "key", "key": "Escape"],
            ]), asciiOnly: false)
        let baseline = screen()
        var sent: [String] = []
        var reports: [String] = []
        var paced = 0
        var refreshes = 0
        let outcome = try await VNCBatchRunner.run(
            steps: steps, baseline: baseline, state: saved, lastPointer: nil,
            send: { step, targets in
                sent.append(VNCBatchReport.describe(step, state: saved))
                if case .click = step.action { XCTAssertEqual(targets.count, 1) }
            },
            refresh: {
                refreshes += 1
                return baseline
            },
            pace: { _ in paced += 1 },
            report: { reports.append($0) })
        XCTAssertEqual(sent, ["click \"File\"", "type \"hi\"", "click \"Sort\"", "key \"Escape\""])
        XCTAssertEqual(outcome.completed, 4)
        XCTAssertNil(outcome.stoppedAt)
        XCTAssertEqual(refreshes, 1, "only the later ref step (step 3) refreshes and checks")
        XCTAssertEqual(paced, 3, "pace between steps, not after the last")
        XCTAssertEqual(reports.count, 4)
        XCTAssertTrue(reports.allSatisfy { $0.hasSuffix(" ok") })
        XCTAssertEqual(outcome.lastPointer, VNCBatchPoint(x: 130, y: 70))
    }

    func testRunnerStopsBeforeALaterChangedRefAndSkipsItsStep() async throws {
        let saved = state()
        let steps = try VNCBatch.parse(
            try json([
                ["action": "click", "ref": 1],
                ["action": "click", "x": 5, "y": 5],
                ["action": "click", "ref": 2],
                ["action": "key", "key": "Escape"],
            ]), asciiOnly: false)
        var before = screen()
        drawText(&before, x: 104, y: 64)
        var changed = screen()
        for y in 60..<80 { for x in 100..<160 { changed.set(x: x, y: y, color: 0x00AA00) } }
        var sent: [String] = []
        var reports: [String] = []
        var refreshes = 0
        let outcome = try await VNCBatchRunner.run(
            steps: steps, baseline: before, state: saved, lastPointer: VNCBatchPoint(x: 1, y: 1),
            send: { step, _ in sent.append(VNCBatchReport.describe(step, state: saved)) },
            refresh: {
                refreshes += 1
                return changed
            },
            pace: { _ in },
            report: { reports.append($0) })
        XCTAssertEqual(sent, ["click \"File\"", "click 5,5"], "x/y steps are sent as asked")
        XCTAssertEqual(outcome.completed, 2)
        XCTAssertEqual(outcome.stoppedAt, 2)
        XCTAssertNotNil(outcome.finalFrame)
        XCTAssertEqual(refreshes, 1)
        XCTAssertEqual(reports.last, "step 3 click \"Sort\" STOPPED: the screen changed there; look again")
        XCTAssertEqual(outcome.lastPointer, VNCBatchPoint(x: 5, y: 5))
    }

    /// Words in a document, and a menu with the same words that takes `opensAfter` looks to open.
    private func clickSort(opensAfter: Int) async throws -> (at: VNCBatchPoint?, looks: Int) {
        let steps = try VNCBatch.parse(
            try json([["action": "click", "ref": 1], ["action": "click", "says": "Sort"]]), asciiOnly: false)
        var closed = screen()
        drawText(&closed, x: 10, y: 70)
        var opened = closed
        drawText(&opened, x: 120, y: 30)
        let menuPixel = opened.pixel(x: 120, y: 30)
        let inDocument = OCRLine(text: "Sort", confidence: 1, x: 10, y: 70, w: 46, h: 12)
        let inMenu = OCRLine(text: "Sort", confidence: 1, x: 120, y: 30, w: 46, h: 12)
        var looks = 0
        var last: VNCBatchPoint?
        _ = try await VNCBatchRunner.run(
            steps: steps, baseline: closed, state: state(), lastPointer: nil,
            send: { _, targets in last = targets.first },
            refresh: {
                looks += 1
                return looks > opensAfter ? opened : closed
            },
            pace: { _ in }, report: { _ in },
            recognize: { frame in
                frame.pixel(x: 120, y: 30) == menuPixel ? [inDocument, inMenu] : [inDocument]
            })
        return (last, looks)
    }

    func testASlowMenuIsWaitedForInsteadOfClickingTheSameWordsBehindIt() async throws {
        let clicked = try await clickSort(opensAfter: 3)
        XCTAssertEqual(clicked.at, VNCBatchPoint(x: 143, y: 36))
    }

    func testWordsThatWereAlreadyThereAreClickedWhenNothingNewAppears() async throws {
        let clicked = try await clickSort(opensAfter: 1000)
        XCTAssertEqual(clicked.at, VNCBatchPoint(x: 33, y: 76))
        XCTAssertGreaterThan(clicked.looks, 3)
    }

    /// The step before was done without these steps, by a press; its menu takes `opensAfter` looks to open.
    private func clickSortAfterAPress(opensAfter: Int) async throws -> VNCBatchPoint? {
        let steps = try VNCBatch.parse(try json([["action": "click", "says": "Sort"]]), asciiOnly: false)
        var closed = screen()
        drawText(&closed, x: 10, y: 70)
        var opened = closed
        drawText(&opened, x: 120, y: 30)
        let menuPixel = opened.pixel(x: 120, y: 30)
        let inDocument = OCRLine(text: "Sort", confidence: 1, x: 10, y: 70, w: 46, h: 12)
        let inMenu = OCRLine(text: "Sort", confidence: 1, x: 120, y: 30, w: 46, h: 12)
        var looks = 0
        var last: VNCBatchPoint?
        _ = try await VNCBatchRunner.run(
            steps: steps, baseline: opensAfter == 0 ? opened : closed, previousStepFrame: closed, state: nil, lastPointer: nil,
            send: { _, targets in last = targets.first },
            refresh: {
                looks += 1
                return looks > opensAfter ? opened : closed
            },
            pace: { _ in }, report: { _ in },
            recognize: { frame in
                frame.pixel(x: 120, y: 30) == menuPixel ? [inDocument, inMenu] : [inDocument]
            })
        return last
    }

    func testTheFirstStepTellsNewFromOldByThePictureFromBeforeAPress() async throws {
        for opensAfter in [0, 3] {
            let clicked = try await clickSortAfterAPress(opensAfter: opensAfter)
            XCTAssertEqual(clicked, VNCBatchPoint(x: 143, y: 36))
        }
        let old = try await clickSortAfterAPress(opensAfter: 1000)
        XCTAssertEqual(old, VNCBatchPoint(x: 33, y: 76))
    }

    /// Clicks "Sort", which the screen says in `places`, with `more` in the step.
    private func clickOneOf(_ places: [(Int, Int)], _ more: [String: Any] = [:]) async throws
        -> (at: [VNCBatchPoint], outcome: VNCBatchOutcome, reports: [String])
    {
        let step = ["action": "click", "says": "Sort"].merging(more) { $1 }
        let steps = try VNCBatch.parse(try json([step, ["action": "key", "key": "a"]]), asciiOnly: false)
        var sent: [VNCBatchPoint] = []
        var reports: [String] = []
        let outcome = try await VNCBatchRunner.run(
            steps: steps, baseline: screen(), state: nil, lastPointer: nil,
            send: { _, targets in sent += targets }, refresh: { self.screen() }, pace: { _ in },
            report: { reports.append($0) },
            recognize: { _ in places.map { OCRLine(text: "Sort", confidence: 1, x: $0.0, y: $0.1, w: 40, h: 10) } })
        return (sent, outcome, reports)
    }

    func testANumberPicksOneOfSeveralPlaces() async throws {
        let places = [(10, 90), (10, 30), (100, 31)]
        for (number, x, y) in [(1, 30, 35), (2, 120, 36), (3, 30, 95), (-1, 30, 95)] {
            let ran = try await clickOneOf(places, ["number": number])
            XCTAssertEqual(ran.at, [VNCBatchPoint(x: x, y: y)])
            XCTAssertEqual(ran.outcome.completed, 2)
        }
        let second = try await clickOneOf(places, ["number": 2])
        XCTAssertEqual(second.reports[0], "step 1 click #2 \"Sort\" at 120,36 ok")
    }

    func testSeveralPlacesAreListedAsANumberCountsThem() async throws {
        let ran = try await clickOneOf([(10, 90), (10, 30)])
        XCTAssertTrue(ran.at.isEmpty)
        XCTAssertTrue(ran.outcome.unresolved)
        XCTAssertEqual(ran.reports, [
            "step 1 click \"Sort\" STOPPED: 2 places on the screen say that, none new; say which by its number",
            "  1. \"Sort\" at 10,30 40x10", "  2. \"Sort\" at 10,90 40x10",
        ])
        let far = try await clickOneOf([(10, 90)], ["number": 2])
        XCTAssertTrue(far.outcome.unresolved && far.at.isEmpty)
        XCTAssertEqual(far.reports.first, "step 1 click #2 \"Sort\" STOPPED: only 1 on the screen says that")
        let none = try await clickOneOf([])
        XCTAssertTrue(none.outcome.unresolved && none.at.isEmpty)
    }

    func testANumberGoesOnlyWithWordsToClick() throws {
        for bad: [String: Any] in [
            ["action": "click", "says": "Sort", "number": 0], ["action": "click", "says": "Sort", "number": -2],
            ["action": "click", "says": "Sort", "number": "2"], ["action": "click", "x": 1, "y": 1, "number": 2],
            ["action": "scroll", "says": "Sort", "number": 2],
        ] { XCTAssertThrowsError(try VNCBatch.parse(try json([bad]), asciiOnly: false), "\(bad)") }
    }

    /// Clicks, then types, with an `expect` on the click that comes true after `opensAfter` looks.
    private func expectDialog(opensAfter: Int) async throws -> (sent: Int, outcome: VNCBatchOutcome, reports: [String]) {
        let steps = try VNCBatch.parse(
            try json([["action": "click", "x": 5, "y": 5, "expect": "Sort"], ["action": "type", "text": "hi"]]),
            asciiOnly: false)
        let closed = screen()
        var opened = closed
        drawText(&opened, x: 120, y: 30)
        let dialogPixel = opened.pixel(x: 120, y: 30)
        var looks = 0
        var sent = 0
        var reports: [String] = []
        let outcome = try await VNCBatchRunner.run(
            steps: steps, baseline: closed, state: nil, lastPointer: nil,
            send: { _, _ in sent += 1 },
            refresh: {
                looks += 1
                return looks > opensAfter ? opened : closed
            },
            pace: { _ in }, report: { reports.append($0) },
            recognize: { frame in
                frame.pixel(x: 120, y: 30) == dialogPixel
                    ? [OCRLine(text: "Sort", confidence: 1, x: 120, y: 30, w: 46, h: 12)] : []
            })
        return (sent, outcome, reports)
    }

    func testABatchGoesOnOnceTheExpectedTextShows() async throws {
        let ran = try await expectDialog(opensAfter: 3)
        XCTAssertEqual(ran.sent, 2)
        XCTAssertEqual(ran.outcome.completed, 2)
    }

    func testABatchStopsAfterAStepWhoseExpectedTextNeverShows() async throws {
        let ran = try await expectDialog(opensAfter: 1000)
        XCTAssertEqual(ran.sent, 1, "nothing after the step that missed is sent")
        XCTAssertEqual(ran.outcome.completed, 0)
        XCTAssertEqual(ran.outcome.stoppedAt, 0)
        XCTAssertFalse(ran.outcome.unresolved, "it was sent")
        XCTAssertEqual(ran.reports, ["step 1 click 5,5 STOPPED: sent, but the screen does not say \"Sort\""])
    }

    func testExpectMustSaySomething() throws {
        for bad: Any in ["", "  ", "…", 3] {
            XCTAssertThrowsError(try VNCBatch.parse(try json([["action": "key", "key": "a", "expect": bad]]), asciiOnly: false))
        }
    }

    func testRunnerDoesNotRefreshBeforeTheFirstStep() async throws {
        let saved = state()
        let steps = try VNCBatch.parse(
            try json([["action": "click", "ref": 1], ["action": "click", "ref": 2]]), asciiOnly: false)
        let baseline = screen()
        var refreshes = 0
        var sent = 0
        _ = try await VNCBatchRunner.run(
            steps: steps, baseline: baseline, state: saved, lastPointer: nil,
            send: { _, _ in sent += 1 },
            refresh: {
                refreshes += 1
                return baseline
            },
            pace: { _ in }, report: { _ in })
        XCTAssertEqual(refreshes, 1, "first step uses the existing state check, not a frame compare")
        XCTAssertEqual(sent, 2)
    }

    func testRunnerDrivesAReplayTransportInOrder() async throws {
        guard let url = Bundle.module.url(forResource: "handshake", withExtension: "bin", subdirectory: "Fixtures")
        else { throw XCTSkip("missing handshake fixture") }
        let transport = ReplayTransport()
        let client = RFBClient(transport: transport)
        transport.push(try Data(contentsOf: url))
        _ = try await client.connect()
        let before = screen()
        let saved = state()
        let steps = try VNCBatch.parse(
            try json([["action": "click", "ref": 1], ["action": "click", "ref": 2]]), asciiOnly: false)
        let outcome = try await VNCBatchRunner.run(
            steps: steps, baseline: before, state: saved, lastPointer: nil,
            send: { _, targets in
                try client.pointer(x: targets[0].x, y: targets[0].y, buttons: 1)
                try client.pointer(x: targets[0].x, y: targets[0].y, buttons: 0)
            },
            refresh: { before },
            pace: { _ in }, report: { _ in })
        XCTAssertEqual(outcome.completed, 2)
        let sent = Array(transport.sent)
        let marker = Array(sent.suffix(24))
        XCTAssertEqualPointer(marker[0..<12], x: 50, y: 30)
        XCTAssertEqualPointer(marker[12..<24], x: 130, y: 70)
    }

    private func XCTAssertEqualPointer(
        _ bytes: ArraySlice<UInt8>, x: Int, y: Int, file: StaticString = #filePath, line: UInt = #line
    ) {
        let start = bytes.startIndex
        XCTAssertEqual(bytes[start], 5, file: file, line: line)
        let px = Int(bytes[start + 2]) << 8 | Int(bytes[start + 3])
        let py = Int(bytes[start + 4]) << 8 | Int(bytes[start + 5])
        XCTAssertEqual(px, x, file: file, line: line)
        XCTAssertEqual(py, y, file: file, line: line)
    }
}
