import Foundation
import XCTest

@testable import VNCCore

final class ObserveTests: XCTestCase {
    func box(_ text: String, _ x: Int, _ y: Int, _ w: Int, _ h: Int, confidence: Double = 0.9) -> ObservedBox {
        ObservedBox(text: text, confidence: confidence, x: x, y: y, w: w, h: h)
    }

    func testReadingOrderNumbersRowsTopToBottomThenLeftToRight() {
        // Deliberately out of order: a lower row first, then two on the same row reversed.
        let boxes = [
            box("bottom", 10, 100, 80, 20),
            box("right", 200, 20, 60, 20),
            box("left", 10, 22, 100, 20),
            box("middle", 120, 21, 50, 20),
            box("top", 400, 0, 50, 18),
        ]
        let numbered = ObservedText.numbered(boxes)
        XCTAssertEqual(numbered.map(\.text), ["top", "left", "middle", "right", "bottom"])
        XCTAssertEqual(numbered.map(\.ref), [1, 2, 3, 4, 5])
    }

    func testReadingOrderTreatsCentresWithinHalfALineAsOneRow() {
        let boxes = [
            box("b", 0, 40, 20, 10),
            box("a", 50, 44, 20, 10), // centre 49 vs 45: within tolerance 5
            box("c", 0, 100, 20, 10),
        ]
        XCTAssertEqual(ObservedText.numbered(boxes).map(\.text), ["b", "a", "c"])
    }

    func testReadingOrderIsStableForIdenticalBoxes() {
        let boxes = [box("z", 0, 0, 10, 10), box("a", 0, 0, 10, 10)]
        XCTAssertEqual(ObservedText.numbered(boxes).map(\.text), ["a", "z"])
        XCTAssertEqual(ObservedText.numbered(boxes.reversed()).map(\.text), ["a", "z"])
    }

    func testRefCentreMathUsesWholePixels() {
        XCTAssertEqual(box("x", 10, 20, 100, 30).centerX, 60)
        XCTAssertEqual(box("x", 10, 20, 100, 30).centerY, 35)
        XCTAssertEqual(box("x", 0, 0, 11, 9).centerX, 5)
        XCTAssertEqual(box("x", 0, 0, 11, 9).centerY, 4)
    }

    func testStateRoundTripAndMode600() throws {
        let home = NSTemporaryDirectory() + "wrangle-observe-test-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: home) }
        let state = ObserveState(
            endpoint: "127.0.0.1:5912", width: 1920, height: 1080, state: "deadbeef",
            timestamp: "2026-01-01T00:00:00Z",
            refs: ObservedText.numbered([box("clock", 900, 10, 80, 20), box("Update System", 1500, 20, 200, 30)]))
        try ObserveStateStore.save(state, home: home)

        let url = ObserveStateStore.fileURL(for: "127.0.0.1:5912", home: home)
        XCTAssertEqual(url.lastPathComponent, "127.0.0.1_5912.json")
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)

        let loaded = try ObserveStateStore.load(endpoint: "127.0.0.1:5912", home: home)
        XCTAssertEqual(loaded, state)
        XCTAssertNil(try ObserveStateStore.load(endpoint: "127.0.0.1:5900", home: home))
    }

    func testStateSaveReplacesAnExistingFileAtomically() throws {
        let home = NSTemporaryDirectory() + "wrangle-observe-test-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: home) }
        let first = ObserveState(
            endpoint: "vm:5900", width: 800, height: 600, state: "aaaaaaaa", timestamp: "t1",
            refs: [box("one", 0, 0, 10, 10)])
        let second = ObserveState(
            endpoint: "vm:5900", width: 800, height: 600, state: "bbbbbbbb", timestamp: "t2",
            refs: [box("two", 5, 5, 10, 10)])
        try ObserveStateStore.save(first, home: home)
        try ObserveStateStore.save(second, home: home)
        XCTAssertEqual(try ObserveStateStore.load(endpoint: "vm:5900", home: home), second)
        let files = try FileManager.default.contentsOfDirectory(
            atPath: ObserveStateStore.directory(home: home).path)
        XCTAssertEqual(files, ["vm_5900.json"], "no temp file is left behind")
    }

    func testRefResolutionRefusesWithoutStateOutOfRangeOrAfterResize() {
        let state = ObserveState(
            endpoint: "vm:5900", width: 800, height: 600, state: "abc", timestamp: "t",
            refs: ObservedText.numbered([box("a", 10, 20, 100, 30)]))

        XCTAssertThrowsError(
            try RefResolver.resolve(
                ref: 1, state: nil, currentWidth: 800, currentHeight: 600, endpoint: "vm:5900")
        ) { error in
            XCTAssertEqual(error as? VNCStateError, .noState("vm:5900"))
            XCTAssertTrue("\(error)".contains("observe"))
        }
        XCTAssertThrowsError(
            try RefResolver.resolve(
                ref: 2, state: state, currentWidth: 800, currentHeight: 600, endpoint: "vm:5900")
        ) { error in
            XCTAssertEqual(error as? VNCStateError, .outOfRange(2, 1))
            XCTAssertTrue("\(error)".contains("observe again"))
        }
        XCTAssertThrowsError(
            try RefResolver.resolve(
                ref: 0, state: state, currentWidth: 800, currentHeight: 600, endpoint: "vm:5900")
        ) { error in
            XCTAssertEqual(error as? VNCStateError, .outOfRange(0, 1))
        }
        XCTAssertThrowsError(
            try RefResolver.resolve(
                ref: 1, state: state, currentWidth: 1024, currentHeight: 768, endpoint: "vm:5900")
        ) { error in
            XCTAssertEqual(
                error as? VNCStateError,
                .sizeChanged(observedWidth: 800, observedHeight: 600, currentWidth: 1024, currentHeight: 768))
            XCTAssertTrue("\(error)".contains("observe again"))
        }
        let point = try? RefResolver.resolve(
            ref: 1, state: state, currentWidth: 800, currentHeight: 600, endpoint: "vm:5900")
        XCTAssertEqual(point?.x, 60)
        XCTAssertEqual(point?.y, 35)
    }

    func testRefHitFindsTextAndIconBoxesWithTolerance() {
        let text = ObservedBox(ref: 1, kind: .text, text: "File", confidence: 0.9, x: 100, y: 50, w: 40, h: 20)
        let icon = ObservedBox(ref: 2, kind: .icon, text: "icon", confidence: 0.8, x: 300, y: 10, w: 30, h: 30)
        let boxes = [text, icon]

        XCTAssertEqual(RefResolver.hit(x: 120, y: 60, in: boxes, tolerance: 0)?.ref, 1)
        XCTAssertEqual(RefResolver.hit(x: 315, y: 25, in: boxes, tolerance: 0)?.ref, 2)
        XCTAssertNil(RefResolver.hit(x: 150, y: 60, in: boxes, tolerance: 0))

        // A 10 px tolerance counts a point 10 px past the edge as on the box, but not 11 px past.
        XCTAssertEqual(RefResolver.hit(x: 150, y: 60, in: boxes, tolerance: 10)?.ref, 1)
        XCTAssertEqual(RefResolver.hit(x: 90, y: 40, in: boxes, tolerance: 10)?.ref, 1)
        XCTAssertNil(RefResolver.hit(x: 151, y: 60, in: boxes, tolerance: 10))
        XCTAssertNil(RefResolver.hit(x: 89, y: 60, in: boxes, tolerance: 10))
        XCTAssertEqual(RefResolver.hit(x: 340, y: 25, in: boxes, tolerance: 10)?.ref, 2)
        XCTAssertNil(RefResolver.hit(x: 341, y: 25, in: boxes, tolerance: 10))

        // Negative tolerance is treated as no padding; an empty list hits nothing.
        XCTAssertNil(RefResolver.hit(x: 150, y: 60, in: boxes, tolerance: -5))
        XCTAssertNil(RefResolver.hit(x: 120, y: 60, in: [], tolerance: 10))
        XCTAssertEqual(RefResolver.defaultToleranceFraction, 0.01)
    }

    func testFrameHashIsStableAndTracksPixels() {
        var frame = Framebuffer(width: 4, height: 4)
        let first = FrameHash.shortHash(frame)
        XCTAssertEqual(first, FrameHash.shortHash(frame))
        XCTAssertEqual(first.count, 8)
        frame.set(x: 1, y: 1, color: 0x0012_3456)
        XCTAssertNotEqual(first, FrameHash.shortHash(frame))
    }

    func testGroundEscalationTextMatchingRule() {
        XCTAssertTrue(RefResolver.textMatches("Focus", description: "turn on Do Not Disturb (in Focus)"))
        XCTAssertTrue(RefResolver.textMatches("Wi-Fi", description: "the Wi-Fi icon in the menu bar"))
        XCTAssertTrue(RefResolver.textMatches("Control Center", description: "the Control Center icon in the menu bar"))
        XCTAssertTrue(RefResolver.textMatches("  Battery  ", description: "battery status"))
        XCTAssertTrue(RefResolver.textMatches("Focus Mode", description: "switch on mode"))
        XCTAssertTrueStopwordOnly("the menu", description: "the Dock icon")
        XCTAssertTrue(RefResolver.textMatches("Dock", description: "the 'Dock' icon"))
        XCTAssertTrue(RefResolver.textMatches("Focus", description: "click \u{201C}Focus\u{201D}"))
        XCTAssertFalse(RefResolver.textMatches("Wi-Fi", description: "the Bluetooth icon"))
        XCTAssertFalse(RefResolver.textMatches("Focus", description: "the Control Center icon in the menu bar"))
        XCTAssertFalse(RefResolver.textMatches("x", description: "xylophone"))
        XCTAssertFalse(RefResolver.textMatches("the", description: "Dock icon"))
        XCTAssertFalse(RefResolver.textMatches("", description: "anything"))
        XCTAssertEqual(RefResolver.normalizeText("  Wi-Fi / Menu!! "), "wi fi menu")

        let text = ObservedBox(ref: 12, kind: .text, text: "Focus", confidence: 0.9, x: 0, y: 0, w: 10, h: 10)
        let icon = ObservedBox(ref: 44, kind: .icon, text: "icon", confidence: 0.8, x: 0, y: 0, w: 10, h: 10)
        XCTAssertEqual(RefResolver.checkEscalation(hit: nil, description: "Focus"), .noRef)
        XCTAssertEqual(RefResolver.checkEscalation(hit: icon, description: "the Focus icon"), .icon(ref: 44))
        XCTAssertEqual(
            RefResolver.checkEscalation(hit: text, description: "turn on Focus"),
            .textMatches(ref: 12, text: "Focus"))
        XCTAssertEqual(
            RefResolver.checkEscalation(hit: text, description: "turn on Do Not Disturb"),
            .textMismatch(ref: 12, text: "Focus"))
    }

    private func XCTAssertTrueStopwordOnly(_ ref: String, description: String) {
        XCTAssertFalse(RefResolver.textMatches(ref, description: description), "only stopwords: \(ref)")
    }
}
