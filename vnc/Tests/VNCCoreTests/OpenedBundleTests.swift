import XCTest
import VNCCore

final class OpenedBundleTests: XCTestCase {
    func testRunningNameIsNotTheBundleName() {
        let file = URL(fileURLWithPath: "/Applications/Sample Editor.app")
        XCTAssertTrue(AppNames.opened(file, running: file))
        XCTAssertFalse(AppNames.opened(file, running: URL(fileURLWithPath: "/Applications/Editor.app")))
        XCTAssertFalse(AppNames.opened(file, running: nil))
    }
}
