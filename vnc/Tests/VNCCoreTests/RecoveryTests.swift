import XCTest
import VNCCore

final class RecoveryTests: XCTestCase {
    func testOnlyOneUnlockedNoteInAnOrdinaryCollection() {
        let note = "ICMNoteListCell, Note[id=22222222-2222-2222-2222-222222222222]"
        for title in ["All on My Mac – 4 notes", "iCloud – 2 notes", "Notes – 1 note", "Garden – 3 notes"] {
            XCTAssertTrue(Recovery.note(title, cells: [note], lockAvailable: true), title)
        }
        XCTAssertTrue(Recovery.note("iCloud – 4 notes", cells: [note], lockAvailable: true, shared: false))
        XCTAssertFalse(Recovery.note("All on My Mac – 4 notes", cells: [note, note], lockAvailable: true))
        XCTAssertFalse(Recovery.note("All on My Mac – 4 notes", cells: [note], lockAvailable: false))
        XCTAssertFalse(Recovery.note("All on My Mac – 4 notes", cells: [note], lockAvailable: true, shared: true))
        for collection in ["Shared", "Recently Deleted", "Recently Deleted – 2 notes", "Shared – 3 notes", "",
                           "All on My Mac – 4 notes – Shared"] {
            XCTAssertFalse(Recovery.note(collection, cells: [note], lockAvailable: true), collection)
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
