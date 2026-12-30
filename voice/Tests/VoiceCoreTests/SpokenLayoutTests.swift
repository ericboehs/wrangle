import XCTest
@testable import VoiceCore

final class SpokenLayoutTests: XCTestCase {
    func testNoEarlyLayoutOrPartialPlacement() throws {
        var opening = Opening(names: ["Notes", "Safari"])
        for prefix in ["open Notes on", "open Notes on the", "open Notes on the left", "open Notes on the left and Safari"] {
            XCTAssertNil(opening.observe(prefix))
        }
        for tail in ["to", "to the", "to the left", "and", "and Sa", "and Safari", "and Safari side by side"] {
            var trial = Opening(names: ["Notes", "Safari"])
            for _ in 0..<2 { XCTAssertNil(trial.observe("Open Notes " + tail), tail) }
        }
        let batch = #"[{"action":"open","app":"Notes"},{"action":"place","to":"left-half"}]"#
        let plan = try Plan(request: "put Notes on the left", batch: batch, app: "Safari")
        XCTAssertFalse(plan.shortPause)
        XCTAssertFalse(plan.risky)
        XCTAssertFalse(plan.offersAgent)
    }
}
