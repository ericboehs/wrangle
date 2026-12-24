import Testing
@testable import VoiceCore

@Suite struct LaunchTests {
    @Test func takesHowToListenAndAnswer() throws {
        let launch = try Launch(["--key", "cmd+k", "--no-speak", "--agent", "a/model", "--agent-direct"], test: false)
        #expect(launch.chord == "cmd+k" && !launch.speak && launch.agent == "a/model" && launch.direct && !launch.dry)
        #expect(try Launch(["--key", "k", "--agent", ""], test: false).agent == "")
        #expect(try Launch(["--key", "k", "--dry-run", "--heard", "new tab"], test: false).heard == "new tab")
        #expect(try Launch(["--key", "k", "--audio", "a.wav"], test: true).audio == "a.wav")
    }

    /// Any program can start the app, so it can neither name what runs nor say what to do.
    @Test(arguments: [
        ["--ruby", "/tmp/x", "--wrangle", "/tmp/y", "--key", "k"], ["--key", "k", "--wrangle", "/tmp/y"],
        ["--agents", "/tmp/relay", "/tmp", "--key", "k"], ["--key", "k", "--agent", "/tmp/pi", "/tmp", ""],
        ["--key", "k", "--heard", "click Allow"], ["--key", "k", "--audio", "yes.wav"], ["--key"], [],
        ["--key", "k", "--agent-direct"], ["--key", "k", "--dry-run", "--agent", ""],
    ])
    func refusesProgramsPathsAndWords(_ args: [String]) {
        #expect(throws: Refusal.self) { try Launch(args, test: false) }
    }
}
