import XCTest
@testable import VNCCore

final class SeekTests: XCTestCase {
    func testOnlyVideoOrOnlyPlayingVideo() {
        XCTAssertNil(Seek.choose([]))
        XCTAssertNil(Seek.choose([.play, .play]))
        XCTAssertNil(Seek.choose([.pause, .pause]))
        XCTAssertEqual(Seek.choose([.play]), 0)
        XCTAssertEqual(Seek.choose([.play, .pause, .play]), 1)
    }

    func testLocalSignedSecondsAndCombinedLimit() throws {
        XCTAssertEqual(try LocalBatch.parse(#"[{"action":"seek","seconds":-45}]"#, guarded: true), [.seek(seconds: -45)])
        for value in ["true", "0", "601", "-601", "3.5", "null", "\"5\"", "-9223372036854775808"] {
            XCTAssertThrowsError(try LocalBatch.parse("[{\"action\":\"seek\",\"seconds\":\(value)}]"))
        }
        XCTAssertThrowsError(try LocalBatch.parse(#"[{"action":"seek","seconds":45,"key":"Right"}]"#))
        XCTAssertThrowsError(try LocalBatch.parse(#"[{"action":"seek","seconds":600},{"action":"seek","seconds":-5}]"#))
    }

    func testBoundsAndStepBudget() {
        let forward = Seek(seconds: 45, start: 20, end: 80)
        XCTAssertEqual(forward.steps, 9)
        XCTAssertTrue(forward.confirmed(71, elapsed: 1))
        XCTAssertFalse(forward.confirmed(72, elapsed: 1))
        XCTAssertFalse(forward.confirmed(19, elapsed: 0))
        let back = Seek(seconds: -12, start: 6, end: 80)
        XCTAssertEqual(back.steps, 2)
        XCTAssertTrue(back.atLimit(0))
        XCTAssertTrue(back.report(0).contains("start"))
        XCTAssertFalse(back.confirmed(6, elapsed: 2))
        let nearEnd = Seek(seconds: 120, start: 79, end: 80)
        XCTAssertEqual(nearEnd.steps, 1)
        XCTAssertTrue(nearEnd.report(80).contains("end"))
        XCTAssertFalse(nearEnd.confirmed(79, elapsed: 0))
        XCTAssertEqual(Seek(seconds: -2, start: 2, end: 80).steps, 0)
        XCTAssertEqual(Seek(seconds: 13, start: 2, end: 80).seconds, 15)
        XCTAssertEqual(Seek(seconds: -600, start: 700, end: 800).steps, 120)
    }
}
