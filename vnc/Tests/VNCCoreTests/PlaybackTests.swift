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

    func testOnlyPlainTransportClicksCanUseAFocusedWatchPage() throws {
        for label in ["Play", "the play button", "play on YouTube"] {
            XCTAssertEqual(Playback.frontClick(label), .play)
        }
        XCTAssertEqual(Playback.frontClick("Pause"), .pause)
        XCTAssertNil(Playback.frontClick("play next"))
        XCTAssertNil(Playback.frontClick("Play/Pause"))
        let numbered = try LocalBatch.parse(#"[{"action":"click","says":"Play","number":2}]"#)
        XCTAssertNil(Playback.frontClick(LocalBatch.loneClick(numbered)))
        XCTAssertFalse(Playback.watchPage(URL(string: "https://www.youtube.com/results?search_query=play")!))
    }

    func testMusicControlsMustOfferOneExactAction() {
        XCTAssertEqual(Playback.transport("Play"), .play)
        XCTAssertEqual(Playback.transport("Pause"), .pause)
        for label in [nil, "Play/Pause", "Play Pause", "Pause All", "Replay", "play"] {
            XCTAssertNil(Playback.transport(label))
        }
        XCTAssertEqual(Playback.Target.music.bundle, "com.apple.Music")
        XCTAssertEqual(Playback.Target.spotify.bundle, "com.spotify.client")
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

    func testChoiceAcrossApps() {
        let video = Playback.Candidate(.youtube, .pause)
        let music = Playback.Candidate(.music, .pause)
        let paused = Playback.Candidate(.spotify, .play)
        XCTAssertEqual(Playback.pause.decide([paused, music, paused]), .use(1))
        XCTAssertEqual(Playback.pause.decide([video, music]), .explain("Say \"pause YouTube\" or \"pause Music\"."))
        XCTAssertEqual(Playback.pause.decide([video, .init(.music, .pause, focused: true)]), .use(1))
        XCTAssertEqual(Playback.pause.decide([music, .init(.youtube, .pause, focused: true)]), .use(1))
        XCTAssertEqual(Playback.pause.decide([paused, paused]), .explain("Nothing is playing."))
        XCTAssertEqual(Playback.pause.decide([video, .init(.spotify, .play, focused: true)]), .use(1))
        XCTAssertEqual(Playback.play.decide([video, .init(.music, nil, focused: true)]), .use(1))
        XCTAssertEqual(Playback.play.decide([.init(.music, nil), video]), .use(1))
        XCTAssertEqual(Playback.play.decide([.init(.music, nil)], named: true), .use(0))
        XCTAssertEqual(Playback.pause.decide([]), .missing)
        XCTAssertEqual(Playback.play.decide([paused]), .use(0))
        XCTAssertEqual(Playback.play.decide([music]), .use(0))
        XCTAssertEqual(Playback.play.decide([video, video]), .explain("Bring the YouTube window you want to the front."))
        XCTAssertEqual(Playback.play.decide([video, music]), .explain("Say \"play YouTube\" or \"play Music\"."))
        XCTAssertEqual(Playback.play.decide([music, paused]), .explain("Say \"play Music\" or \"play Spotify\"."))
        XCTAssertEqual(Playback.play.decide([]), .missing)
        XCTAssertEqual(Playback.pause.decide([video, .init(.music, nil)]),
                       .explain("Cannot tell whether Music is playing; nothing pressed"))
    }

    func testPlaybackIsASeparateStepEvenWhenGuarded() throws {
        XCTAssertEqual(try LocalBatch.parse(#"[{"action":"play"},{"action":"pause"}]"#, guarded: true),
                       [.playback(.play), .playback(.pause)])
        XCTAssertThrowsError(try LocalBatch.parse(#"[{"action":"pause","says":"Delete"}]"#))
        XCTAssertEqual(try LocalBatch.parse(#"[{"action":"pause","app":"Spotify"}]"#, guarded: true),
                       [.playback(.pause, app: .spotify)])
        for value in [#""Notes""#, "false", "null", #""Spotify","wait":1"#] {
            XCTAssertThrowsError(try LocalBatch.parse(#"[{"action":"play","app":\#(value)}]"#, guarded: true))
        }
    }
}
