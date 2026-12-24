import XCTest

@testable import VNCCore

final class TextSelectTests: XCTestCase {
    private let text = "12 Main Street, Springfield\n\nThe budget is small. It’s the second sentence.\n  Another budget line\n"

    private func selected(_ wanted: TextSelection) -> String? {
        guard case .range(let range) = wanted.range(in: text) else { return nil }
        return (text as NSString).substring(with: range)
    }

    func testWordsAreFoundWholeOnceAndNeverGuessed() {
        XCTAssertEqual(selected(TextSelection(says: "main  street")), "Main Street")
        XCTAssertEqual(selected(TextSelection(says: "it's the")), "It’s the")
        XCTAssertEqual(TextSelection(says: "budget").range(in: text), .ambiguous(2))
        XCTAssertEqual(TextSelection(says: "budge").range(in: text), .none)
        XCTAssertEqual(TextSelection(says: "budget", number: 2).range(in: text),
                       .range((text as NSString).range(of: "budget", options: .backwards)))
        XCTAssertEqual(TextSelection(says: "budget", number: -1).range(in: text),
                       TextSelection(says: "budget", number: 2).range(in: text))
        XCTAssertEqual(TextSelection(says: "budget", number: 3).range(in: text), .none)
        XCTAssertEqual(TextSelection(says: "main (street").range(in: text), .none)
    }

    func testUnitsByNumberAndByWords() {
        XCTAssertEqual(selected(TextSelection(unit: .paragraph, number: 2)), "The budget is small. It’s the second sentence.")
        XCTAssertEqual(selected(TextSelection(unit: .paragraph, number: -1)), "Another budget line")
        XCTAssertEqual(selected(TextSelection(says: "second", unit: .sentence)), "It’s the second sentence.")
        XCTAssertEqual(selected(TextSelection(unit: .word, number: 2)), "Main")
        XCTAssertEqual(TextSelection(says: "budget", unit: .paragraph).range(in: text), .ambiguous(2))
        XCTAssertEqual(TextSelection(unit: .paragraph, number: 9).range(in: text), .none)
    }

    func testFromSomeWordsToOthers() {
        XCTAssertEqual(selected(TextSelection(says: "The budget", to: "sentence.")), "The budget is small. It’s the second sentence.")
        XCTAssertEqual(TextSelection(says: "Another", to: "Main").range(in: text), .none)
    }

    func testFieldsAreCheckedWhole() {
        XCTAssertEqual(TextSelection(fields: ["action": "select", "unit": "paragraph", "number": 2]),
                       TextSelection(unit: .paragraph, number: 2))
        let bad: [[String: Any]] = [[:], ["unit": "paragraph"], ["number": 2], ["says": " "], ["says": "a", "x": 1], ["to": "b"],
                                    ["says": "a", "unit": "row"], ["says": "a", "number": 0], ["says": 3],
                                    ["says": "a", "to": "b", "unit": "word"]]
        for fields in bad { XCTAssertNil(TextSelection(fields: fields), "\(fields)") }
    }

    func testTheSelectionIsCompared() {
        XCTAssertTrue(TextSelection(says: "budget").matches(selected: "Budget."))
        XCTAssertFalse(TextSelection(says: "budget").matches(selected: "the budget"))
        XCTAssertTrue(TextSelection(says: "The budget", to: "small").matches(selected: "The budget is\nsmall."))
        XCTAssertFalse(TextSelection(says: "The budget", to: "small").matches(selected: "The budget is"))
        XCTAssertFalse(TextSelection(unit: .word, number: 1).matches(selected: "x"))
    }

    func testPlacesOnTheScreen() {
        func line(_ text: String, x: Int, y: Int) -> OCRLine {
            var at = x
            let words = text.split(separator: " ").map { word -> OCRWord in
                defer { at += (word.count + 1) * 10 }
                return OCRWord(text: String(word), confidence: 1, x: at, y: y, w: word.count * 10, h: 20)
            }
            return OCRLine(text: text, confidence: 1, x: x, y: y, w: text.count * 10, h: 20, words: words)
        }
        let lines = [line("Our budget, small.", x: 100, y: 100), line("ends here today", x: 100, y: 130)]
        XCTAssertEqual(TextSelection(says: "budget").onScreen(lines), .points(from: CGPoint(x: 141, y: 110), to: CGPoint(x: 209, y: 110)))
        XCTAssertEqual(TextSelection(says: "small", to: "here").onScreen(lines),
                       .points(from: CGPoint(x: 221, y: 110), to: CGPoint(x: 189, y: 140)))
        XCTAssertEqual(TextSelection(says: "here", to: "small").onScreen(lines), .none)
        XCTAssertEqual(TextSelection(says: "here").onScreen(lines + lines), .ambiguous(2))
        XCTAssertEqual(TextSelection(unit: .paragraph, number: 1).onScreen(lines), .none)
    }

    func testClipboardKeysAndSecrets() {
        XCTAssertEqual(ClipboardKey([Keysyms.meta, 0x63]), .copy)
        XCTAssertEqual(ClipboardKey([Keysyms.meta, 0x78]), .cut)
        XCTAssertEqual(ClipboardKey([Keysyms.meta, 0x76]), .paste)
        XCTAssertEqual(ClipboardKey([Keysyms.meta, Keysyms.shift, 0x76]), .paste)
        XCTAssertNil(ClipboardKey([Keysyms.control, 0x76]))
        XCTAssertNil(ClipboardKey([0x76]))
        XCTAssertNil(ClipboardKey.secretReason(["public.utf8-plain-text"], change: 3))
        let reason = ClipboardKey.secretReason(["public.utf8-plain-text", "org.nspasteboard.ConcealedType"], change: 3)
        XCTAssertNotNil(reason)
        XCTAssertNotEqual(reason, ClipboardKey.secretReason(["org.nspasteboard.ConcealedType"], change: 4))
    }

    func testOnlyTextIsPressed() {
        XCTAssertTrue(FocusGuard.selectableText(["AXStaticText", "AXGroup", "AXWebArea", "AXWindow"]))
        for roles in [["AXStaticText", "AXLink", "AXWebArea"], ["AXButton"], ["AXStaticText", "AXToolbar"], [], [""]] {
            XCTAssertFalse(FocusGuard.selectableText(roles), "\(roles)")
        }
    }

    func testSelectIsAStepOfItsOwn() throws {
        let parts = try LocalBatch.parse(#"[{"action":"select","says":"budget"},{"action":"key","key":"super+c"}]"#)
        XCTAssertEqual(parts.first, .select(TextSelection(says: "budget"), number: 1))
        XCTAssertEqual(parts.count, 2)
        XCTAssertThrowsError(try LocalBatch.parse(#"[{"action":"select"}]"#))
    }
}

final class SelectPressTests: XCTestCase {
    func testNeverPressesOnSomethingThatDoesSomething() {
        XCTAssertTrue(FocusGuard.selectableText(["AXStaticText", "AXGroup", "AXWebArea"]))
        XCTAssertFalse(FocusGuard.selectableText(["AXStaticText", "AXGroup", "AXWebArea"], pressable: true))
        XCTAssertFalse(FocusGuard.selectableText(["AXStaticText", "AXCell", "AXRow", "AXTable"]))
    }
}
