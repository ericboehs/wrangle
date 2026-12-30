import XCTest
import VNCCore

final class RecoveryTests: XCTestCase {
    func testOnlyOneUnlockedLocalNoteInTheOrdinaryCollection() {
        let note = "ICMNoteListCell, Note[id=22222222-2222-2222-2222-222222222222]"
        let title = "All on My Mac – 4 notes"
        XCTAssertTrue(Recovery.note(title, cells: [note], lockAvailable: true))
        XCTAssertFalse(Recovery.note(title, cells: [note, note], lockAvailable: true))
        XCTAssertFalse(Recovery.note(title, cells: [note], lockAvailable: false))
        for collection in ["Shared", "Recently Deleted", "iCloud", "", "All on My Mac – 4 notes – Shared"] {
            XCTAssertFalse(Recovery.note(collection, cells: [note], lockAvailable: true))
        }
    }

    func testOnlyLocalFileOutsideTrashOrSyncRoots() {
        let home = URL(fileURLWithPath: "/Users/guest")
        let url = home.appendingPathComponent("Documents/Poem.txt")
        XCTAssertTrue(Recovery.file([url], home: home))
        XCTAssertFalse(Recovery.file([url, url], home: home))
        for path in [".Trash/Poem", "Library/Mobile Documents/Poem", "Library/CloudStorage/Poem", "../other/Poem"] {
            XCTAssertFalse(Recovery.file([home.appendingPathComponent(path)], home: home))
        }
    }
}
