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
        XCTAssertEqual(plan.budget, .milliseconds(3900))
        XCTAssertTrue(Seek(seconds: 0, start: 1200, end: 1500, absolute: true).feasible)
        XCTAssertFalse(Seek(seconds: 0, start: 1201, end: 1500, absolute: true).feasible)
        XCTAssertEqual(try LocalBatch.parse(#"[{"action":"seek","at":0,"app":"YouTube"}]"#),
                       [.seekTo(0, play: false, named: true)])
        XCTAssertThrowsError(try LocalBatch.parse(#"[{"action":"seek","seconds":10,"app":"Music"}]"#))
    }

    func testBeforeFirstPress() {
        XCTAssertTrue(Seek.tooShort(-2, absolute: false))
        XCTAssertTrue(Seek.tooShort(1, absolute: false))
        XCTAssertFalse(Seek.tooShort(3, absolute: false))
        XCTAssertFalse(Seek.tooShort(0, absolute: true))
        let plan = Seek(seconds: 45, start: 100, end: 350)
        XCTAssertFalse(plan.stable(position: 101, maximum: 351, playing: true))
        XCTAssertFalse(plan.stable(position: 130, maximum: 350, playing: true))
        XCTAssertTrue(plan.stable(position: 101, maximum: 350, playing: true))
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
        XCTAssertTrue(forward.explains(25, from: 20, forward: true, playing: false))
        XCTAssertFalse(forward.explains(65, from: 20, forward: true, playing: true))
        XCTAssertFalse(back.explains(40, from: 6, forward: false, playing: false))
        XCTAssertTrue(back.report(0).contains("start"))
        XCTAssertFalse(back.reached(6))
        let nearEnd = Seek(seconds: 120, start: 79, end: 80)
        XCTAssertEqual(nearEnd.steps, 1)
        XCTAssertEqual(nearEnd.target, 75)
        XCTAssertTrue(nearEnd.report(75).contains("end"))
        XCTAssertFalse(nearEnd.reached(79))
        XCTAssertEqual(Seek(seconds: -2, start: 2, end: 80).steps, 0)
        XCTAssertEqual(Seek(seconds: 13, start: 2, end: 80).seconds, 15)
        XCTAssertEqual(Seek(seconds: -600, start: 700, end: 800).steps, 120)
    }
}
