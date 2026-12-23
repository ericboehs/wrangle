import Foundation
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

    @Test func everySentenceRubyReadsReachesRuby() throws {
        let root = (0..<4).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let file = root.appending(path: "test/fixtures/voice_agent_sentences.txt")
        let sentences = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(sentences.count > 15)
        for sentence in sentences { #expect(Agents.might(sentence), "\(sentence)") }
        for other in ["open Botsun Builder", "focus Safari", "type hello", "click Save", "scroll down"] {
            #expect(!Agents.might(other), "\(other)")
        }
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
        #expect(pressed == .down)
        #expect(confirm.pending == question)
        let released = confirm.release(now: start + .seconds(1) + .milliseconds(100))
        #expect(released == .send(question))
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

    @Test func holdingTheKeyOnAQuestionDropsItAndNeverSends() {
        let start = ContinuousClock.now
        let question = Agents.Question(pid: 1, name: "Wrangler", words: "misheard words")
        var confirm = Agents.Confirm()
        confirm.offer(question, now: start)
        let down = start + .seconds(1)
        let got1 = confirm.press(now: down)
        #expect(got1 == .down)
        let got2 = confirm.hold(now: down + .milliseconds(100))
        #expect(!got2)
        let got3 = confirm.hold(now: down + Session.tap)
        #expect(got3)
        #expect(confirm.pending == nil)
        let got4 = confirm.release(now: down + .seconds(2))
        #expect(got4 == .none)

        // Released late without the hold noticed: dropped, not sent.
        confirm.offer(question, now: start)
        let got5 = confirm.press(now: down)
        #expect(got5 == .down)
        let got6 = confirm.release(now: down + .milliseconds(500))
        #expect(got6 == .dropped)
        #expect(confirm.pending == nil)

        // An early press is no tap at all.
        confirm.offer(question, now: start)
        let got7 = confirm.press(now: start + .milliseconds(100))
        #expect(got7 == .early)
        let got8 = confirm.release(now: start + .milliseconds(200))
        #expect(got8 == .none)
        #expect(confirm.pending == question)
    }

    @Test func anUnansweredQuestionExpiresUnlessAKeyIsOnIt() {
        let start = ContinuousClock.now
        let question = Agents.Question(pid: 1, name: "Wrangler", words: "run the tests")
        var confirm = Agents.Confirm()
        confirm.offer(question, now: start)
        let soon = confirm.expire(now: start + .seconds(5))
        #expect(!soon)
        #expect(confirm.pending == question)
        let lapsed = confirm.expire(now: start + Agents.Confirm.wait)
        #expect(lapsed)
        #expect(confirm.pending == nil)

        confirm.offer(question, now: start)
        _ = confirm.press(now: start + .seconds(14))
        let held = confirm.expire(now: start + Agents.Confirm.wait)
        #expect(!held)
    }

    @Test func holdingAnEarlyPressDropsTheQuestionToo() {
        let start = ContinuousClock.now
        let question = Agents.Question(pid: 1, name: "Wrangler", words: "misheard")
        var confirm = Agents.Confirm()
        confirm.offer(question, now: start)
        let pressed = confirm.press(now: start + .milliseconds(100))
        #expect(pressed == .early)
        let tooSoon = confirm.hold(now: start + .milliseconds(200))
        #expect(!tooSoon)
        let dropped = confirm.hold(now: start + .milliseconds(100) + Session.tap)
        #expect(dropped)
        #expect(confirm.pending == nil)
        let released = confirm.release(now: start + .seconds(1))
        #expect(released == .none)
    }

    @Test func whatIsShownIsWhatIsSentAndAllOfItShows() {
        #expect(Agents.Question(pid: 1, name: "Wrangler", words: "run the tests").problem == nil)
        let hidden = Agents.Question(pid: 1, name: "Wrangler", words: "run\u{202E} rm -rf")
        #expect(hidden.problem != nil)
        #expect(hidden.arguments.last == Agents.visible(hidden.words))
        let long = Agents.Question(pid: 1, name: "Wrangler", words: String(repeating: "word ", count: 80))
        #expect(long.problem != nil)
        let lines = Agents.Question(pid: 1, name: "Wrangler", words: "a\nb\nc\nd")
        #expect(lines.problem != nil)
        let name = Agents.Question(pid: 1, name: String(repeating: "N", count: 41), words: "hi")
        #expect(name.problem != nil)
    }

    @Test func answersWaitForQuietAndAreNeverLost() throws {
        let start = ContinuousClock.now
        let plan = try Plan(request: "x", batch: #"[{"action":"key","key":"a"}]"#, app: "Safari")
        let busy: [Session] = [.listening, .running, .confirming(plan, until: start),
                               .asking("x", app: "Safari", until: start), .agent("x", app: "Safari"),
                               .question(1, request: "x", app: "Safari", shown: start, until: start),
                               .tapping(.question(1, request: "x", app: "Safari", shown: start, until: start), since: start)]
        for session in busy { #expect(!Agents.quiet(session, running: false, asking: false, speaking: false)) }
        #expect(!Agents.quiet(.idle, running: true, asking: false, speaking: false))
        #expect(!Agents.quiet(.idle, running: false, asking: true, speaking: false))
        #expect(!Agents.quiet(.idle, running: false, asking: false, speaking: true))
        #expect(Agents.quiet(.idle, running: false, asking: false, speaking: false))

        var inbox = Agents.Inbox<String>()
        inbox.add("one"); inbox.add("two")
        for _ in 0..<1000 { let none = inbox.next(quiet: false); #expect(none == nil) }
        #expect(inbox.items == ["one", "two"])
        let got9 = inbox.next(quiet: true)
        #expect(got9 == "one")
        let got10 = inbox.next(quiet: true)
        #expect(got10 == "two")
        #expect(inbox.isEmpty)
    }

    @Test func theSpeechModelNeverCoversAPendingQuestion() {
        #expect(!Agents.mayAnnounce(.idle, asking: true))
        #expect(!Agents.mayAnnounce(.listening, asking: false))
        #expect(Agents.mayAnnounce(.idle, asking: false))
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
