import Testing
@testable import VoiceCore

@Suite struct LastOptionsTests {
    private let usual = ["--speech", "parakeet", "--key", "ctrl+option+space", "--agent", "", "--agent-direct"]

    @Test func startsAgainAsItLastDid() throws {
        #expect(LastOptions.toKeep(usual) == usual)
        #expect(try LastOptions.args(usual) == usual)
        let quiet = ["--speech", "apple", "--no-vocabulary", "--key", "cmd+shift+k", "--no-speak", "--mouse"]
        #expect(try LastOptions.args(LastOptions.toKeep(quiet)) == quiet)
    }

    @Test func bothTimingSwitchesSurviveRestart() throws {
        let args = usual + ["--no-think-ahead", "--careful-clicks"]
        #expect(try LastOptions.args(LastOptions.toKeep(args)) == args)
    }

    @Test func withNothingRememberedItOnlyListens() throws {
        let launch = try Launch(LastOptions.args(nil), test: false)
        #expect(launch.chord == "ctrl+option+space" && launch.agent == nil && !launch.direct)
    }

    @Test func aFolderToKeepSentencesInIsForgotten() {
        #expect(LastOptions.toKeep(["--speech", "parakeet", "--keep", "/tmp/x"] + usual.dropFirst(2)) == usual)
    }

    /// Only a real start is remembered, so none of these takes the place of the last one.
    @Test(arguments: [["--key", "ctrl+alt+k", "--dry-run"], ["--key", "ctrl+alt+k", "--dry-run", "--heard", "new tab"],
                      ["--key", "ctrl+alt+k", "--audio", "a.wav"], ["--transcribe", "a.wav"], ["--key"], []])
    func aTryIsNotRemembered(_ args: [String]) {
        #expect(LastOptions.toKeep(args) == nil)
    }

    /// Any program can write the app's preferences.
    @Test(arguments: [
        ["--key", "e"], ["--key", "ctrl+alt+k", "--heard", "click Allow"], ["--key", "ctrl+alt+k", "--keep", "/tmp/x"],
        ["--key", "ctrl+alt+k", "--dry-run"], ["--key", "ctrl+alt+k", "--ruby", "/tmp/x"], ["--agent", ""], [], ["--key"],
        ["--key", "ctrl+alt+k", "--agent-direct"], ["--speech", "/tmp/model", "--key", "ctrl+alt+k"],
        ["--key", "ctrl+alt+k", "--audio", "yes.wav"], ["--speech", "apple"], ["--key", "ctrl+alt+k", "--speech"],
        ["--key", "--speech"], ["--speech", "--key"],
    ])
    func whatLaunchRefusesIsRefusedHereToo(_ stored: [String]) {
        #expect { try LastOptions.args(stored) } throws: {
            $0 is Refusal && $0.localizedDescription.hasSuffix("Start it with `wrangle voice`.")
        }
    }

    @Test func anythingButOptionsIsRefused() {
        #expect(throws: Refusal.self) { try LastOptions.args("--key ctrl+alt+k") }
        #expect(throws: Refusal.self) { try LastOptions.args(["--key": "ctrl+alt+k"]) }
    }
}
