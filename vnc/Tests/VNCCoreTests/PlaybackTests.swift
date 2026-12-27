import XCTest
@testable import VNCCore

final class PlaybackTests: XCTestCase {
    func testOnlyYouTubeWatchAddresses() throws {
        for host in ["youtube.com", "www.youtube.com", "m.youtube.com"] {
            XCTAssertTrue(Playback.watchPage(try XCTUnwrap(URL(string: "https://\(host)/watch?t=10&v=abc"))))
        }
        for address in ["http://youtube.com/watch?v=a", "https://youtube.com.example.org/watch?v=a",
                        "https://youtube.com@example.org/watch?v=a", "https://example.org@youtube.com/watch?v=a",
                        "https://youtube.com:8443/watch?v=a", "https://youtube.com/watch/extra?v=a",
                        "https://youtu.be/a", "https://youtube.com/embed/a", "https://youtube.com/watch#?v=a",
                        "https://youtube.com/watch?v=", "https://youtube.com/watch?v=a&v=b"] {
            XCTAssertFalse(Playback.watchPage(try XCTUnwrap(URL(string: address))), address)
        }
    }

    func testOnlyExactEnglishPlayerNames() {
        XCTAssertEqual(Playback.offered(title: "", description: "Play keyboard shortcut k"), .play)
        XCTAssertEqual(Playback.offered(title: "Pause keyboard shortcut k", description: nil), .pause)
        XCTAssertEqual(Playback.offered(title: "Pause (k)", description: "Pause (k)"), .pause)
        XCTAssertEqual(Playback.offered(title: "Pause (k)", description: "Pause keyboard shortcut k"), .pause)
        XCTAssertNil(Playback.offered(title: "Play (k)", description: "Pause keyboard shortcut k"))
        XCTAssertNil(Playback.offered(title: "", description: nil))
        for name in ["Play", "Replay (k)", "Play keyboard shortcut K", "pause (k)", "Play (k) now"] {
            XCTAssertNil(Playback.offered(title: name, description: nil))
            XCTAssertNil(Playback.offered(title: name, description: "Play (k)"))
        }
    }

    func testTheOnePlayingIsPausedAndOnlyALoneOneIsStarted() {
        XCTAssertEqual(Playback.choose(.pause, among: [.play, .pause, .play]), 1)
        XCTAssertNil(Playback.choose(.pause, among: [.pause, .pause]))
        XCTAssertEqual(Playback.choose(.pause, among: [.play, .play]), 0)
        XCTAssertNil(Playback.choose(.pause, among: []))
        XCTAssertEqual(Playback.choose(.play, among: [.play]), 0)
        XCTAssertEqual(Playback.choose(.play, among: [.pause]), 0)
        XCTAssertNil(Playback.choose(.play, among: [.play, .play]))
        XCTAssertNil(Playback.choose(.play, among: [.pause, .play]))
        XCTAssertNil(Playback.choose(.play, among: []))
        XCTAssertNil(Playback.choose(.play, among: [.play], all: false))
        XCTAssertNil(Playback.choose(.pause, among: [.play], all: false))
        XCTAssertEqual(Playback.choose(.pause, among: [.play, .pause], all: false), 1)
    }

    func testPlaybackIsASeparateStepEvenWhenGuarded() throws {
        XCTAssertEqual(try LocalBatch.parse(#"[{"action":"play"},{"action":"pause"}]"#, guarded: true),
                       [.playback(.play), .playback(.pause)])
        XCTAssertThrowsError(try LocalBatch.parse(#"[{"action":"pause","says":"Delete"}]"#))
    }
}
