import XCTest
@testable import VoiceCore

final class CarefulClicksTests: XCTestCase {
    func testCarefulClicksIsIndependentOfMouseAndTracing() throws {
        let args = ["--key", "ctrl+option+space"]
        XCTAssertFalse(try Launch(args, test: false).carefulClicks)
        let launch = try Launch(args + ["--careful-clicks"], test: false)
        XCTAssertTrue(launch.carefulClicks)
        XCTAssertFalse(launch.mouse)
        XCTAssertEqual(Plan.clicking(mouse: false, trace: false, careful: launch.carefulClicks), ["WRANGLE_CAREFUL_CLICKS": "1"])
        XCTAssertNil(Plan.clicking(mouse: true, trace: true)["WRANGLE_CAREFUL_CLICKS"])
    }
}
