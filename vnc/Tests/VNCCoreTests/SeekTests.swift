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

    func testAbsoluteTimeIsOneWholeRequest() throws {
        XCTAssertEqual(try LocalBatch.parse(#"[{"action":"seek","at":150}]"#), [.seekTo(150, play: false)])
        XCTAssertEqual(try LocalBatch.parse(#"[{"action":"seek","at":0,"play":true}]"#), [.seekTo(0, play: true)])
        for extra in ["true", "-1", "1.5", "0,\"play\":1", "1,\"play\":true", "0,\"seconds\":5"] {
            XCTAssertThrowsError(try LocalBatch.parse("[{\"action\":\"seek\",\"at\":\(extra)}]"))
        }
        let plan = Seek(seconds: 150, start: 53, end: 600, absolute: true)
        XCTAssertEqual(plan.target, 150)
        XCTAssertEqual(plan.budget, .seconds(3))
        XCTAssertFalse(Seek(seconds: 0, start: 500, end: 600, absolute: true).feasible)
    }

    func testBoundsAndStepBudget() {
        let forward = Seek(seconds: 45, start: 20, end: 80)
        XCTAssertEqual(forward.steps, 9)
        XCTAssertTrue(forward.reached(67))
        XCTAssertFalse(forward.reached(68))
        XCTAssertFalse(forward.reached(19))
        let back = Seek(seconds: -12, start: 6, end: 80)
        XCTAssertEqual(back.steps, 2)
        XCTAssertTrue(back.reached(0))
        XCTAssertEqual(forward.burst(from: 20), 2)
        XCTAssertEqual(forward.burst(from: 59), 1)
        XCTAssertEqual(forward.burst(from: 64), 0)
        XCTAssertEqual(forward.burst(from: 70), 1)
        XCTAssertTrue(back.report(0).contains("start"))
        XCTAssertFalse(back.reached(6))
        let nearEnd = Seek(seconds: 120, start: 79, end: 80)
        XCTAssertEqual(nearEnd.steps, 1)
        XCTAssertTrue(nearEnd.report(80).contains("end"))
        XCTAssertFalse(nearEnd.reached(79))
        XCTAssertEqual(Seek(seconds: -2, start: 2, end: 80).steps, 0)
        XCTAssertEqual(Seek(seconds: 13, start: 2, end: 80).seconds, 15)
        XCTAssertEqual(Seek(seconds: -600, start: 700, end: 800).steps, 120)
    }
}
