import XCTest
@testable import wrangle_voice

final class TextWarmupTests: XCTestCase {
    func testOnceAcrossSessionsAndNeverOnMainThread() {
        let warmup = TextWarmup()
        let warmed = expectation(description: "first session")
        warmup.start {
            XCTAssertFalse(Thread.isMainThread)
            warmed.fulfill()
        }
        wait(for: [warmed], timeout: 2)
        warmup.stop()
        let again = expectation(description: "second session")
        again.isInverted = true
        warmup.start { again.fulfill() }
        wait(for: [again], timeout: 0.1)
    }

    func testStopCancelsAQueuedRead() {
        let queue = DispatchQueue(label: "queued warm-up")
        let warmup = TextWarmup(queue: queue)
        queue.suspend()
        warmup.start { XCTFail("session ended before the read started") }
        warmup.stop()
        queue.resume()
        queue.sync {}
    }
}
