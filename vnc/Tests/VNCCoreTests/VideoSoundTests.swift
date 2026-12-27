import XCTest
@testable import VNCCore

final class VideoSoundTests: XCTestCase {
    func testExactPlayerNames() {
        XCTAssertEqual(VideoSound.muted(title: "Unmute (m)", description: "Unmute keyboard shortcut m"), true)
        XCTAssertEqual(VideoSound.muted(title: "", description: "Mute (m)"), false)
        XCTAssertNil(VideoSound.muted(title: "Mute (m)", description: "Unmute (m)"))
        XCTAssertNil(VideoSound.muted(title: "Mute microphone", description: nil))
    }

    func testStandaloneControls() throws {
        XCTAssertEqual(try LocalBatch.parse(#"[{"action":"mute"}]"#, guarded: true), [.videoSound(.muted(true))])
        XCTAssertEqual(try LocalBatch.parse(#"[{"action":"unmute"}]"#), [.videoSound(.muted(false))])
        XCTAssertEqual(try LocalBatch.parse(#"[{"action":"volume","points":-20}]"#), [.videoSound(.volume(-20))])
        XCTAssertEqual(try LocalBatch.parse(#"[{"action":"mute","app":"YouTube"}]"#), [.videoSound(.muted(true), named: true)])
        XCTAssertEqual(VideoSound.muted(true).hint, "Say \"mute the video\".")
        XCTAssertThrowsError(try LocalBatch.parse(#"[{"action":"mute"},{"action":"play"}]"#))
        XCTAssertThrowsError(try LocalBatch.parse(#"[{"action":"volume","points":100}]"#))
        XCTAssertThrowsError(try LocalBatch.parse(#"[{"action":"mute","app":"Zoom"}]"#))
    }
}
