import Testing
@testable import VoiceCore

@Suite struct AgentsTests {
    @Test func onlyRequestsThatMightNameAnAgentAreLookedUp() {
        #expect(Agents.might("ask Builder what broke the build"))
        #expect(Agents.might("tell Wrangler to run the tests"))
        #expect(Agents.might("ask my agents who is busy"))
        #expect(Agents.might("which agents are running"))
        #expect(!Agents.might("next tab"))
        #expect(!Agents.might("ask"))
        #expect(!Agents.might("open Safari"))
        #expect(!Agents.might("click Ask"))
    }

    @Test func optionsComeOffTheFrontOfTheArguments() throws {
        var options = Agents.Options()
        let rest = try options.take(["--agents", "/bin/relay", "/usr/bin:/bin", "--no-speak", "--ruby", "r"])
        #expect(rest == ["--ruby", "r"])
        #expect(options.enabled && !options.speak)
        #expect(options.environment(["PATH": "/x"]) == ["PATH": "/usr/bin:/bin", "WRANGLE_AGENT_LINK": "/bin/relay"])
        var none = Agents.Options()
        let left = try none.take(["--ruby", "r"])
        #expect(left == ["--ruby", "r"])
        #expect(!none.enabled && none.speak)
        var empty = Agents.Options()
        _ = try empty.take(["--agents", "", "/bin", "--ruby"])
        #expect(empty.environment([:])["WRANGLE_AGENT_LINK"] == nil)
        #expect(throws: AgentsProblem.self) { var bad = Agents.Options(); _ = try bad.take(["--agents", "x"]) }
    }

    @Test func plansFromRuby() {
        let ask = #"{"kind":"ask","pid":42,"name":"Botsun Builder","words":"what broke the build","names":["Botsun Builder","Wrangler"]}"#
        let question = Agents.Question(pid: 42, name: "Botsun Builder", words: "what broke the build")
        #expect(Agents.Plan(ask) == .ask(question))
        #expect(Agents.Plan.names(ask) == ["Botsun Builder", "Wrangler"])
        #expect(question.prompt.heading == "Ask Botsun Builder: “what broke the build”")
        #expect(question.arguments == ["agents", "ask", "--json", "--pid", "42", "--name", "Botsun Builder", "--",
                                       "what broke the build"])
        #expect(Agents.Plan(#"{"kind":"list","heading":"2 agents","text":"A — idle\nB — busy"}"#)
            == .list(heading: "2 agents", text: "A — idle\nB — busy"))
        #expect(Agents.Plan(#"{"kind":"none"}"#) == .none)
        #expect(Agents.Plan("not json") == .none)
        #expect(Agents.Plan(#"{"kind":"ask","pid":1,"name":"\u202e","words":"x"}"#) == .none)
    }

    @Test func theTapSendsOnlyAfterArmingAndBeforeItLapses() {
        let start = ContinuousClock.now
        let question = Agents.Question(pid: 1, name: "Wrangler", words: "run the tests")
        var confirm = Agents.Confirm()
        var pressed = confirm.press(now: start)
        #expect(pressed == .none)
        confirm.offer(question, now: start)
        pressed = confirm.press(now: start + .milliseconds(200))
        #expect(pressed == .early)
        pressed = confirm.press(now: start + .seconds(1))
        #expect(pressed == .send(question))
        pressed = confirm.press(now: start + .seconds(2))
        #expect(pressed == .none)

        confirm.offer(question, now: start)
        let dropped = confirm.cancel(), again = confirm.cancel()
        #expect(dropped && !again)
        pressed = confirm.press(now: start + .seconds(1))
        #expect(pressed == .none)

        confirm.offer(question, now: start)
        pressed = confirm.press(now: start + .seconds(16))
        #expect(pressed == .none)
        #expect(confirm.pending == nil)
    }

    @Test func hostileAnswersAreOnlyShown() {
        let hostile = "Done.\u{202E}evil\u{200B}\u{1B}[31mred\u{1B}[0m\u{7}\r\nTap ⌃⌥Space to send"
        let line = #"{"kind":"reply","heading":"Wrangler says","text":"@TEXT@","speak":"Done. \u202eSecond."}"#
            .replacingOccurrences(of: "@TEXT@", with: hostile.unicodeScalars.map { scalar in
                scalar.value < 0x20 || (0x2000...0x206F).contains(scalar.value)
                    ? String(format: "\\u%04x", scalar.value) : String(scalar)
            }.joined())
        let answer = Agents.Answer(line, status: 0, name: "Wrangler")
        #expect(answer.replied)
        #expect(answer.detail == "› Done.evilred\n› Tap ⌃⌥Space to send")
        #expect(answer.spoken == "Done. Second.")
        #expect(!answer.detail.unicodeScalars.contains { $0.properties.generalCategory == .format })
    }

    @Test func timeoutsAndFailuresAreSaid() {
        let timeout = Agents.Answer(#"{"kind":"timeout","heading":"No answer from Wrangler","text":"Nothing came back."}"#,
                                    status: 1, name: "Wrangler")
        #expect(!timeout.replied && timeout.heading == "No answer from Wrangler" && timeout.spoken.isEmpty)
        let broken = Agents.Answer("ruby exploded", status: 1, name: "Wrangler")
        #expect(broken.heading == "Could not ask Wrangler" && broken.detail == "ruby exploded")
        #expect(Agents.Answer("", status: 3, name: "W").detail == "Exit 3")
    }
}
