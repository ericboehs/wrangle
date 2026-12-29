import Testing
@testable import VoiceCore

@Suite struct LaunchTests {
    @Test func namesThePermissionsAsSystemSettingsDoes() {
        #expect(Permission.missing(control: true, screen: true).isEmpty)
        #expect(Permission.missing(control: true, screen: false) == ["Screen & System Audio Recording"])
        let control = Permission.missing(control: false, screen: true).joined()
        #expect(control.contains("Accessibility") && control.contains("System & App Protection Override"))
    }

    @Test func takesHowToListenAndAnswer() throws {
        let launch = try Launch(["--key", "cmd+shift+k", "--no-speak", "--agent", "a/model", "--agent-direct"], test: false)
        #expect(launch.chord == "cmd+shift+k" && !launch.speak && launch.agent == "a/model" && launch.direct && !launch.dry)
        #expect(!launch.mouse)
        #expect(launch.thinkAhead)
        #expect(try !Launch(["--key", "ctrl+alt+k", "--no-think-ahead"], test: false).thinkAhead)
        #expect(try Launch(["--key", "ctrl+alt+k", "--mouse"], test: false).mouse)
        #expect(try Launch(["--key", "ctrl+alt+k", "--agent", ""], test: false).agent == "")
        #expect(try Launch(["--key", "ctrl+alt+k", "--dry-run", "--heard", "new tab"], test: false).heard == "new tab")
        #expect(try Launch(["--key", "ctrl+alt+k", "--audio", "a.wav"], test: true).audio == "a.wav")
    }

    /// Any program can start the app, so it can neither name what runs nor say what to do.
    @Test(arguments: [
        ["--ruby", "/tmp/x", "--wrangle", "/tmp/y", "--key", "ctrl+alt+k"],
        ["--key", "ctrl+alt+k", "--wrangle", "/tmp/y"],
        ["--agents", "/tmp/relay", "/tmp", "--key", "ctrl+alt+k"],
        ["--key", "ctrl+alt+k", "--agent", "/tmp/pi", "/tmp", ""],
        ["--key", "ctrl+alt+k", "--heard", "click Allow"], ["--key", "ctrl+alt+k", "--audio", "yes.wav"], ["--key"], [],
        ["--key", "ctrl+alt+k", "--agent-direct"], ["--key", "ctrl+alt+k", "--dry-run", "--agent", ""],
    ])
    func refusesProgramsPathsAndWords(_ args: [String]) {
        #expect(throws: Refusal.self) { try Launch(args, test: false) }
    }

    /// Whoever starts the app picks the shortcut, so it can never be one that typing presses.
    @Test(arguments: ["ctrl+option+space", "Control+Option+Space", "cmd+shift+e", "ctrl+cmd+1"])
    func aShortcutWithTwoModifiersIsTaken(_ chord: String) throws {
        #expect(try Launch(["--key", chord], test: false).chord == chord)
    }

    @Test(arguments: ["space", "e", "shift+e", "option+e", "option+shift+e", "cmd+c", "ctrl+control+e", "ctrl+ctrl+e"])
    func aShortcutThatTypingPressesIsRefused(_ chord: String) {
        #expect { try Launch(["--key", chord], test: false) } throws: {
            $0.localizedDescription.contains("Control or Command with another modifier")
        }
    }
}
