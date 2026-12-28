import XCTest
@testable import wrangle_voice

final class TextWarmupTests: XCTestCase {
    func testOnlyOnceAMinuteAndNeverOnMainThread() {
        var warmup = TextWarmup()
        let start = ContinuousClock.now
        let warmed = expectation(description: "first speech and a minute later")
        warmed.expectedFulfillmentCount = 2
        for second in [0, 1, 59, 60, 61] {
            warmup.speechStarted(at: start + .seconds(second)) {
                XCTAssertFalse(Thread.isMainThread)
                XCTAssertTrue(second == 0 || second == 60)
                warmed.fulfill()
            }
        }
        wait(for: [warmed], timeout: 2)
    }
}
