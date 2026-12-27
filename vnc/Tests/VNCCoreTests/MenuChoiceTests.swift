import XCTest
@testable import VNCCore

final class MenuChoiceTests: XCTestCase {
    private let choice = MenuChoice(menu: "File", item: "New Note")!
    private func entry(_ name: String, _ enabled: Bool = true) -> MenuChoice.Entry { .init(name, enabled: enabled) }

    func testOnlyAUniqueEnabledExactCommand() {
        let note = entry("New Note")
        XCTAssertEqual(choice.index(in: [entry("Other"), entry("New Note…")], bar: false), 1)
        for entries in [[note, note], [note, entry("New Note…", false)], [entry("New Note", false)],
                        [entry("New Note Window")], [entry("NewNote")], [entry("New Note!")]] {
            XCTAssertNil(choice.index(in: entries, bar: false))
        }
        XCTAssertNil(choice.index(in: [entry("File")], bar: true))
        XCTAssertEqual(choice.index(in: [entry("Apple"), entry("File")], bar: true), 1)
    }

    func testAGreyCommandIsNamedAsSuch() {
        XCTAssertTrue(choice.isOff(in: [entry("Open"), entry("New Note…", false)]))
        for entries in [[], [entry("New Note")], [entry("New Note", false), entry("New Note")]] { XCTAssertFalse(choice.isOff(in: entries)) }
    }

    func testRenamedReorderedDisabledOrDuplicatedBetweenLooks() {
        let before = [entry("New Note")]
        XCTAssertTrue(choice.unchanged(before, before, bar: false))
        for now in [[entry("Delete")], [entry("New Note…")], [entry("New Note", false)], before + before,
                    [entry("Open")] + before] {
            XCTAssertFalse(choice.unchanged(before, now, bar: false))
        }
    }

    func testPasteIsKnownByTheItemsOwnName() {
        for name in ["Paste", "Paste…", "PASTE", "Paste and Match Style"] { XCTAssertEqual(ClipboardKey(menuItem: name), .paste, name) }
        XCTAssertEqual(ClipboardKey(menuItem: "Copy Link"), .copy)
        XCTAssertEqual(ClipboardKey(menuItem: "Cut"), .cut)
        for name in ["Pasteboard", "New Note", "…", ""] { XCTAssertNil(ClipboardKey(menuItem: name), name) }
    }

    func testOnlyOneAllowedMenuInOneLocalStep() throws {
        let step = #"{"action":"choose","menu":"File","says":"New Note"}"#
        XCTAssertEqual(try LocalBatch.parse("[\(step)]"), [.choose(choice)])
        XCTAssertThrowsError(try LocalBatch.parse("[\(step),\(step)]"))
        XCTAssertThrowsError(try LocalBatch.parse("[\(step.dropLast()),\"number\":1}]"))
        for name in ["Apple", "", "Services", "Terminal"] { XCTAssertNil(MenuChoice(menu: name, item: "Open")) }
        for name in ["Services", "Quit Notes", "Log Out…", "", "New > Note", "New\nNote"] {
            XCTAssertNil(MenuChoice(menu: "File", item: name))
        }
    }
}
