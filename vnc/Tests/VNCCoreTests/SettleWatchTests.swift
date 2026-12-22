import XCTest

@testable import VNCCore

final class SettleWatchTests: XCTestCase {
    /// When the wait ends, for updates that come at these times after the input.
    private func ends(_ times: [Double], before: Int = 5) -> Double {
        let watch = SettleWatch(baseline: before)
        var state = watch.begin(updates: before)
        for tick in 0... {
            let elapsed = Double(tick) * 0.025
            if watch.done(&state, updates: before + times.filter { $0 <= elapsed }.count, elapsed: elapsed) { return elapsed }
        }
        return 0
    }

    func testItEndsSoonAfterTheLastChange() {
        XCTAssertEqual(ends([0.05]), 0.5, accuracy: 0.03, "a highlight is not the end")
        XCTAssertEqual(ends([0.3]), 0.6, accuracy: 0.03)
        XCTAssertEqual(ends([0.05, 0.25, 0.5]), 0.8, accuracy: 0.03)
    }

    func testAScreenThatStaysTheSameGetsLonger() {
        XCTAssertEqual(ends([]), 1.0, accuracy: 0.03)
        XCTAssertEqual(ends([0.9]), 1.2, accuracy: 0.03)
    }

    func testAScreenThatNeverStopsIsLeft() {
        XCTAssertEqual(ends((0..<100).map { Double($0) * 0.1 }), 1.5, accuracy: 0.03)
    }
}
