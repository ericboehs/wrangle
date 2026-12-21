import Foundation
import XCTest

@testable import VNCCore

final class HybridMergeTests: XCTestCase {
    func word(_ text: String, _ x: Int, _ y: Int, _ w: Int, _ h: Int) -> OCRWord {
        OCRWord(text: text, confidence: 0.9, x: x, y: y, w: w, h: h)
    }

    func line(
        _ text: String, _ x: Int, _ y: Int, _ w: Int, _ h: Int, words: [OCRWord] = []
    ) -> OCRLine {
        OCRLine(text: text, confidence: 0.9, x: x, y: y, w: w, h: h, words: words)
    }

    func detector(_ x: Int, _ y: Int, _ w: Int, _ h: Int, score: Double = 0.5) -> DetectorBox {
        DetectorBox(x: x, y: y, w: w, h: h, score: score)
    }

    func testMenuBarLineIsSplitIntoPerItemRefs() {
        // Vision reads the whole menu bar as one line; the detector sees each item.
        let words = [
            word("Safari", 10, 5, 50, 16),
            word("File", 90, 5, 30, 16),
            word("Edit", 150, 5, 30, 16),
            word("View", 210, 5, 34, 16),
        ]
        let line = line("Safari File Edit View", 0, 0, 300, 28, words: words)
        let boxes = [
            detector(2, 2, 70, 24), detector(82, 2, 50, 24),
            detector(142, 2, 50, 24), detector(202, 2, 52, 24),
        ]
        let merged = ObservedText.numbered(HybridMerge.merge(lines: [line], detector: boxes))
        XCTAssertEqual(merged.map(\.kind), [.text, .text, .text, .text])
        XCTAssertEqual(merged.map(\.text), ["Safari", "File", "Edit", "View"])
        XCTAssertEqual(merged.map(\.x), [2, 82, 142, 202])
        XCTAssertEqual(merged.map(\.ref), [1, 2, 3, 4])
    }

    func testSplitBoxWithNoWordsBecomesIcon() {
        let words = [word("Safari", 10, 5, 50, 16), word("File", 90, 5, 30, 16)]
        let line = line("Safari File", 0, 0, 200, 28, words: words)
        let boxes = [detector(2, 2, 70, 24), detector(82, 2, 50, 24), detector(150, 2, 40, 24)]
        let merged = ObservedText.numbered(HybridMerge.merge(lines: [line], detector: boxes))
        XCTAssertEqual(merged.map(\.text), ["Safari", "File", "icon"])
        XCTAssertEqual(merged.map(\.kind), [.text, .text, .icon])
    }

    func testTrafficLightsInsideATitleLineBecomeIconRefs() {
        // Vision groups the window title and the three traffic lights into one line.
        let words = [word("wrangle-notes.txt", 220, 12, 150, 16)]
        let line = line("wrangle-notes.txt", 100, 10, 400, 28, words: words)
        let boxes = [
            detector(110, 14, 14, 14, score: 0.47),
            detector(130, 14, 14, 14, score: 0.41),
            detector(150, 14, 14, 14, score: 0.39),
        ]
        let merged = ObservedText.numbered(HybridMerge.merge(lines: [line], detector: boxes))
        XCTAssertEqual(merged.count, 3)
        XCTAssertEqual(merged.map(\.kind), [.icon, .icon, .icon])
        XCTAssertEqual(merged.map(\.text), ["icon", "icon", "icon"])
        XCTAssertEqual(merged.map(\.x), [110, 130, 150])
    }

    func testPlainTextLineIsKeptAndDroppedBoxInsideItDoesNotDuplicate() {
        let line = line("Hello world", 0, 100, 200, 30)
        let inside = detector(10, 105, 20, 20)
        let merged = ObservedText.numbered(HybridMerge.merge(lines: [line], detector: [inside]))
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].kind, .text)
        XCTAssertEqual(merged[0].text, "Hello world")
        XCTAssertEqual(merged[0].x, 0)
    }

    func testDetectorBoxWithNoTextBecomesAnIconInReadingOrder() {
        let line = line("Top", 10, 10, 50, 20)
        let icon = detector(300, 200, 24, 24, score: 0.8)
        let merged = ObservedText.numbered(HybridMerge.merge(lines: [line], detector: [icon]))
        XCTAssertEqual(merged.map(\.text), ["Top", "icon"])
        XCTAssertEqual(merged.map(\.kind), [.text, .icon])
        XCTAssertEqual(merged.map(\.ref), [1, 2])
    }

    func testDetectorJSONParsesBBoxAndScore() throws {
        let json = """
            [{"bbox":[10,20,30,40],"score":0.75},
             {"bbox":[1.4,2.6,3.2,4.8],"score":0.1}]
            """
        let boxes = try IconDetector.parse(Data(json.utf8))
        XCTAssertEqual(boxes.count, 2)
        XCTAssertEqual(boxes[0], DetectorBox(x: 10, y: 20, w: 30, h: 40, score: 0.75))
        XCTAssertEqual(boxes[1], DetectorBox(x: 1, y: 3, w: 3, h: 5, score: 0.1))
        XCTAssertThrowsError(try IconDetector.parse(Data("not json".utf8)))
        XCTAssertThrowsError(try IconDetector.parse(Data("[{\"bbox\":[1,2,3],\"score\":0.5}]".utf8)))
        XCTAssertThrowsError(try IconDetector.parse(Data("[{\"bbox\":[1,2,0,4],\"score\":0.5}]".utf8)))
    }

    func testDetectorRunsACommandAndParsesItsStdout() throws {
        let dir = NSTemporaryDirectory() + "wrangle-detector-test-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let script = dir + "/detect.sh"
        try "#!/bin/sh\nprintf '[{\"bbox\":[5,6,7,8],\"score\":0.9}]'\n".write(
            toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script)
        let boxes = try IconDetector.run(command: script, imagePath: "/tmp/ignored.png", timeout: 2)
        XCTAssertEqual(boxes, [DetectorBox(x: 5, y: 6, w: 7, h: 8, score: 0.9)])
    }

    func testTimeoutAndFailureFallBackToOneLineNoteWithoutThrowing() throws {
        let dir = NSTemporaryDirectory() + "wrangle-detector-test-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let slow = dir + "/slow.sh"
        try "#!/bin/sh\nsleep 5\n".write(toFile: slow, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: slow)

        let started = Date()
        let timedOut = IconDetector.runOrFallback(
            command: slow, imagePath: "/tmp/ignored.png", timeout: 0.2)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertEqual(timedOut.boxes, [])
        let note = try XCTUnwrap(timedOut.note)
        XCTAssertTrue(note.contains("timed out"))
        XCTAssertTrue(note.contains("using Vision only"))
        XCTAssertEqual(note.split(whereSeparator: \.isNewline).count, 1)

        let failing = IconDetector.runOrFallback(
            command: "/bin/sh -c 'echo boom >&2; exit 3'", imagePath: "/tmp/ignored.png", timeout: 2)
        XCTAssertEqual(failing.boxes, [])
        XCTAssertTrue(failing.note?.contains("status 3") ?? false)
        XCTAssertEqual(failing.note?.split(whereSeparator: \.isNewline).count, 1)
    }

    func testLargeEmptyDetectorBoxesAreDropped() {
        // 1000x1000 screen, 8% = 80,000 px. A 300x300 empty pane (9%) is noise; 280x280 (7.84%) stays.
        let empty = detector(0, 0, 300, 300)
        let underLimit = detector(0, 0, 280, 280)
        let filtered = HybridMerge.filterEmptyLargeBoxes(
            [empty, underLimit], lines: [], screenWidth: 1000, screenHeight: 1000)
        XCTAssertEqual(filtered, [underLimit])

        let merged = ObservedText.numbered(
            HybridMerge.merge(
                lines: [], detector: [empty, underLimit], screenWidth: 1000, screenHeight: 1000))
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].x, 0)
        XCTAssertEqual(merged[0].w, 280)
    }

    func testLargeDetectorBoxWithTextInsideIsKept() {
        let textLine = line("Inside", 10, 10, 80, 20, words: [word("Inside", 10, 10, 80, 20)])
        let big = detector(0, 0, 500, 500)
        let filtered = HybridMerge.filterEmptyLargeBoxes(
            [big], lines: [textLine], screenWidth: 1000, screenHeight: 1000)
        XCTAssertEqual(filtered, [big])

        let wordless = line("Centre", 240, 240, 20, 20)
        let withWordlessLine = HybridMerge.filterEmptyLargeBoxes(
            [big], lines: [wordless], screenWidth: 1000, screenHeight: 1000)
        XCTAssertEqual(withWordlessLine, [big])
    }

    func testLargeEmptyBoxAreaFractionIsConfigurable() {
        let box = detector(0, 0, 300, 300)  // 9% of 1000x1000
        XCTAssertEqual(
            HybridMerge.filterEmptyLargeBoxes(
                [box], lines: [], screenWidth: 1000, screenHeight: 1000, maxAreaFraction: 0.08),
            [])
        XCTAssertEqual(
            HybridMerge.filterEmptyLargeBoxes(
                [box], lines: [], screenWidth: 1000, screenHeight: 1000, maxAreaFraction: 0.10),
            [box])
        XCTAssertEqual(
            HybridMerge.filterEmptyLargeBoxes(
                [box], lines: [], screenWidth: 0, screenHeight: 0),
            [box])
    }

    func testIconKindSurvivesStateRoundTrip() throws {
        let home = NSTemporaryDirectory() + "wrangle-observe-kind-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: home) }
        let state = ObserveState(
            endpoint: "vm:5900", width: 100, height: 100, state: "abc", timestamp: "t",
            refs: ObservedText.numbered([
                ObservedBox(kind: .icon, text: "icon", confidence: 0.5, x: 1, y: 2, w: 3, h: 4),
                ObservedBox(kind: .text, text: "File", confidence: 0.9, x: 5, y: 6, w: 7, h: 8),
            ]))
        try ObserveStateStore.save(state, home: home)
        let loaded = try XCTUnwrap(ObserveStateStore.load(endpoint: "vm:5900", home: home))
        XCTAssertEqual(loaded, state)
        XCTAssertEqual(loaded.refs.map(\.kind), [.icon, .text])
    }
}
