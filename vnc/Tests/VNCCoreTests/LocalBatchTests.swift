import XCTest

@testable import VNCCore

final class LocalBatchTests: XCTestCase {
    func testOpeningsSplitTheStepsAndTheirNumbersGoOn() throws {
        let parts = try LocalBatch.parse(
            #"[{"action":"key","key":"super+t"},{"action":"open","app":"TextEdit"},{"action":"type","text":"hi"},{"action":"click","says":"File"},{"action":"open","url":"https://example.com"}]"#)
        XCTAssertEqual(parts.count, 4)
        guard case .steps(let one, first: 1) = parts[0], case .steps(let two, first: 3) = parts[2] else {
            return XCTFail("\(parts)")
        }
        XCTAssertEqual([one.count, two.count], [1, 2])
        XCTAssertEqual(parts[1], .openApp("TextEdit"))
        XCTAssertEqual(parts[3], .openURL(URL(string: "https://example.com")!))
    }

    func testTheWheelIsAStepOfItsOwn() throws {
        let parts = try LocalBatch.parse(#"[{"action":"key","key":"a"},{"action":"wheel","to":"top"}]"#)
        XCTAssertEqual(parts.last, .wheel(.top, number: 2))
        XCTAssertThrowsError(try LocalBatch.parse(#"[{"action":"wheel","to":"left"}]"#))
    }

    func testWhatThisMacDoesNotTakeIsRefusedWhole() {
        for bad in [
            "{}", "[]", #"[{"action":"open"}]"#, #"[{"action":"open","url":"file:///etc/passwd"}]"#,
            #"[{"action":"click","x":1,"y":2}]"#, #"[{"action":"click","ref":2}]"#,
            #"[{"action":"key","key":"a"},{"action":"scroll","says":"File"}]"#,
        ] {
            XCTAssertThrowsError(try LocalBatch.parse(bad), bad)
        }
    }

    func testAnUncheckedSelectionStopsWhatWouldChangeText() throws {
        func stops(_ rest: String, single: Bool = false) throws -> Bool {
            let parts = try LocalBatch.parse(#"[{"action":"select","says":"budget"}"# + rest + "]")
            return LocalBatch.stopsAfterUnchecked(Array(parts.dropFirst()), single: single)
        }
        for step in [#"{"action":"key","key":"super+x"}"#, #"{"action":"key","key":"super+v"}"#,
                     #"{"action":"type","text":"a"}"#, #"{"action":"key","key":"Delete"}"#,
                     #"{"action":"key","key":"super+c"},{"action":"open","app":"Notes"},{"action":"key","key":"super+v"}"#] {
            XCTAssertTrue(try stops("," + step), step)
        }
        XCTAssertFalse(try stops(""))
        XCTAssertFalse(try stops(#",{"action":"key","key":"super+c"}"#))
        XCTAssertTrue(try stops("", single: true))
    }

    func testHidingAnApp() throws {
        let parts = try LocalBatch.parse(#"[{"action":"hide","app":"Slack"},{"action":"key","key":"super+t"}]"#)
        XCTAssertEqual(parts.first, .hideApp("Slack"))
        XCTAssertEqual(parts.count, 2)
        XCTAssertThrowsError(try LocalBatch.parse(#"[{"action":"hide"}]"#))
    }
}
