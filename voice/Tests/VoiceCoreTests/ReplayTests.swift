import Foundation
import Testing
@testable import VoiceCore

@Suite struct ReplayTests {
    @Test func everyPhraseAndTheOnesThatAreNotPhrases() {
        let saved: (String) -> Bool = { $0 == "go to billing" }
        #expect(Replay.command("Remember that as go to billing.", knows: saved) == .rememberAs("go to billing"))
        #expect(Replay.command("remember this as Go to Billing", knows: saved) == .rememberAs("go to billing"))
        #expect(Replay.command("Please, remember that as go to billing!", knows: saved) == .rememberAs("go to billing"))
        #expect(Replay.command("Hey Wrangle, remember that.", knows: saved) == .remember)
        #expect(Replay.command("What do you remember?", knows: saved) == .list)
        #expect(Replay.command("show go to billing please", knows: saved) == .show("go to billing"))
        #expect(Replay.command("Forget go to billing", knows: saved) == .forget("go to billing"))

        for sentence in ["save that as go to billing", "remember that I have a meeting", "I remember that",
                         "show me the billing page", "forget it", "show go to billing", "forget go to billing"] {
            #expect(Replay.command(sentence, knows: { _ in false }) == nil, "\(sentence)")
        }
        #expect(Replay.command("remember that as", knows: saved) == nil)
    }

    @Test func aNameOnlyMatchesTheWholeSentence() {
        let names = ["go to billing"]
        #expect(Replay.match("go to billing", in: names) == "go to billing")
        #expect(Replay.match("Go to Billing!", in: names) == "go to billing")
        #expect(Replay.match("please go to billing", in: names) == "go to billing")
        #expect(Replay.match("go to billing please", in: names) == "go to billing")
        #expect(Replay.match("can you go to billing", in: names) == "go to billing")
        for sentence in ["go to billing now", "go to billings", "go to billing and scroll down",
                         "show go to billing", "please go to billing now"] {
            #expect(Replay.match(sentence, in: names) == nil, "\(sentence)")
        }
    }

    @Test func theSessionsOwnWordsAreRefusedAsNames() {
        for name in ["yes", "no", "stop", "continue", "wait", "stop listening", "yes do it", "hold on",
                     "no thanks", "never mind", "forget it", "remember that", "what do you remember", "pause"] {
            #expect(Replay.nameProblem(name) != nil, "\(name)")
        }
        #expect(Replay.nameProblem("go to billing") == nil)
        #expect(Replay.nameProblem("open my inbox") == nil)
    }

    private func good(_ request: String = "Open GitHub billing") -> LastGood {
        LastGood(request: request,
                 ran: .array([.object(["step": .object(["action": .string("open"), "url": .string("https://github.com")]),
                                       "app": .string("Safari"), "bundle": .string("com.apple.Safari"),
                                       "site": .string(""), "said": .bool(true), "changed": .bool(true)])]),
                 end: .object(["app": .string("Safari"), "bundle": .string("com.apple.Safari"), "site": .string("github.com")]))
    }

    @Test func thatIsGoneAfterAFailureOrANewerRequest() {
        var memory = ReplayMemory()
        memory.finished(good())
        #expect(memory.that != nil)
        memory.failed()
        #expect(memory.that == nil)

        memory.finished(good())
        memory.requestStarted(remember: false)
        #expect(memory.that == nil)

        memory.finished(good())
        memory.requestStarted(remember: true)
        #expect(memory.that != nil)
        memory.usedRemember()
        #expect(memory.that == nil)

        memory.finished(good())
        memory.ended()
        #expect(memory.that == nil && memory.buttonCandidate == nil && memory.repairedName == nil)
    }

    @Test func correctionOrStopWhileAReplayRunsGoesTheAgentsWay() {
        let t0 = ContinuousClock.now
        var session = Session(echoFree: true)
        _ = session.toggle(now: t0)
        _ = session.heard(Heard("go to billing", started: t0, ended: t0), now: t0)
        _ = session.delegate()
        _ = session.agentStarted()
        let correction = session.heard(Heard("no, the other one", started: t0 + .seconds(1), ended: t0 + .seconds(2)),
                                       now: t0 + .seconds(2))
        #expect(correction == [.say("no, the other one")])
        let stop = session.heard(Heard("stop", started: t0 + .seconds(3), ended: t0 + .seconds(4)),
                                 now: t0 + .seconds(4))
        #expect(stop == [.stopAction])
        #expect(session.phase == .stopping(.agent))
    }

    @MainActor @Test func aPlanMadeAheadInAPauseNeverStartsAReplay() async {
        let routine = ReplayRoutine(name: "go to billing", request: "Open GitHub billing", steps: [], end: ReplayEnd(app: "Safari", bundle: "com.apple.Safari", site: "github.com"))
        let kept = Kept(routines: [routine])
        let ahead = Ahead<PlanKey, String>()
        let key = PlanKey(request: "go to billing", app: "Safari", bundle: "com.apple.Safari", process: 1)
        ahead.begin(key) { "a local plan" }
        #expect(Replay.route("go to billing", kept: kept, bundle: "com.apple.Safari", site: "github.com") == .replay(routine))
        // The ahead plan is not what runs a saved name: it is dropped instead.
        ahead.drop()
        #expect(await ahead.take(key) == nil)
    }

    @Test func aLabelForOneSiteIsNotUsedOnAnother() throws {
        let button = ButtonName(words: "my avatar", label: "Open user navigation menu",
                                bundle: "com.apple.Safari", site: "github.com")
        let kept = Kept(buttons: [button])
        #expect(Replay.route("click my avatar", kept: kept, bundle: "com.apple.Safari", site: "github.com") == .button(button))
        #expect(Replay.route("click my avatar", kept: kept, bundle: "com.apple.Safari", site: "www.github.com") == .button(button))
        #expect(Replay.route("click my avatar", kept: kept, bundle: "com.apple.Safari", site: "gitlab.com") == .usual)
        #expect(Replay.route("click my avatar", kept: kept, bundle: "com.google.Chrome", site: "github.com") == .usual)
        // A browser name is never kept without a site.
        let candidate = Replay.buttonCandidate(asked: "my avatar", ran: .array([.object([
            "step": .object(["action": .string("click"), "says": .string("Open user navigation menu")]),
            "app": .string("Safari"), "bundle": .string("com.apple.Safari"), "site": .string(""),
            "said": .bool(true), "changed": .bool(true)])]))
        #expect(candidate == nil)
        // A risky label still goes through the ordinary plan, which asks every time.
        let risky = ButtonName(words: "trash", label: "Delete", bundle: "com.apple.Safari", site: "github.com")
        let plan = try Replay.buttonPlan(risky, app: "Safari")
        #expect(plan.risky && plan.batch.contains("\"wait\":0.2"))
    }

    @Test func theCheckCardHintsAndButtonCandidate() throws {
        let routine = ReplayRoutine(name: "go to billing", request: "Open GitHub billing",
                                    steps: [ReplayStep(step: .object(["action": .string("open"), "url": .string("https://github.com/settings/billing")]),
                                                       app: "Safari", bundle: "com.apple.Safari", site: "")],
                                    end: ReplayEnd(app: "Safari", bundle: "com.apple.Safari", site: "github.com"))
        struct Out: Encodable {
            let routine: ReplayRoutine
            let card: [String]
            let left_out: [String]
        }
        let json = String(decoding: try JSONEncoder().encode(Out(
            routine: routine, card: ["Open https://github.com/settings/billing"], left_out: ["the text the agent wrote"])), as: UTF8.self)
        guard case let .success(check) = Replay.parseCheck(json) else { Issue.record("check"); return }
        guard case let .success(card) = Replay.makeCard(check, id: 1) else { Issue.record("card"); return }
        #expect(card.words == "Remember “go to billing”?")
        #expect(card.more.contains("Open https://github.com/settings/billing"))
        #expect(card.more.contains("Left out: the text the agent wrote"))
        #expect(card.more.contains("opens without asking"))
        #expect(Replay.parseCheck(#"{"error":"Not a name Wrangle can keep."}"#) == .failure(ReplayFailure("Not a name Wrangle can keep.")))
        // Too long to show whole is refused.
        let long = ReplayCheck(routine: routine, card: Array(repeating: "A long line", count: 12), leftOut: [])
        if case .success = Replay.makeCard(long, id: 2) { Issue.record("too long was accepted") }
        #expect(Replay.buttonHint("my avatar") == "Say “remember that” and “my avatar” will work here at once.")
        #expect(Replay.saveNewWayHint == "Say “remember that” to save the new way.")

        let ran = RawJSON.array([.object([
            "step": .object(["action": .string("click"), "says": .string("Open user navigation menu")]),
            "app": .string("Safari"), "bundle": .string("com.apple.Safari"), "site": .string("github.com"),
            "said": .bool(true), "changed": .bool(true)])])
        #expect(Replay.buttonCandidate(asked: "my avatar", ran: ran)
            == ButtonName(words: "my avatar", label: "Open user navigation menu",
                          bundle: "com.apple.Safari", site: "github.com"))
        let openedThenClicked = RawJSON.array([.object([
            "step": .object(["action": .string("open"), "url": .string("https://github.com")]),
            "app": .string("Safari"), "bundle": .string("com.apple.Safari"), "site": .string(""),
            "said": .bool(true), "changed": .bool(true)]), ran.arrayValue![0]])
        #expect(Replay.buttonCandidate(asked: "my avatar", ran: openedThenClicked) != nil)
        // Two clicks, or a click with the same name, are not one clean new name.
        let two = RawJSON.array([ran.arrayValue![0], ran.arrayValue![0]])
        #expect(Replay.buttonCandidate(asked: "my avatar", ran: two) == nil)
        let same = RawJSON.array([.object([
            "step": .object(["action": .string("click"), "says": .string("my avatar")]),
            "app": .string("Safari"), "bundle": .string("com.apple.Safari"), "site": .string("github.com"),
            "said": .bool(true), "changed": .bool(true)])])
        #expect(Replay.buttonCandidate(asked: "my avatar", ran: same) == nil)
    }

    @Test func protocolCarriesRawRanEndReplayAndReplayReply() throws {
        let done = AgentMessage(#"{"type":"done","request":7,"text":"x","ran":[{"step":{"action":"click"},"app":"Safari","bundle":"com.apple.Safari","site":"github.com","said":true,"changed":true}],"end":{"app":"Safari","bundle":"com.apple.Safari","site":"github.com"},"replayed":false,"repaired":true}"#)
        guard case let .done(text, ran, end, replayed, repaired) = done else { Issue.record("done"); return }
        #expect(text == "x" && replayed == false && repaired == true)
        #expect(ran?.arrayValue?.count == 1 && end?["site"]?.stringValue == "github.com")
        #expect(AgentMessage(#"{"type":"done","text":"x"}"#) == .done("x"))

        let routine = ReplayRoutine(name: "go to billing", request: "Open GitHub billing",
                                    steps: [ReplayStep(step: .object(["action": .string("open"), "url": .string("https://github.com")]),
                                                       app: "Safari", bundle: "com.apple.Safari", site: "")],
                                    end: ReplayEnd(app: "Safari", bundle: "com.apple.Safari", site: "github.com"))
        let line = AgentReply.replay(7, name: "go to billing", app: "Notes", routine: routine).line
        let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(object["type"] as? String == "replay" && object["id"] as? Int == 7)
        #expect(object["name"] as? String == "go to billing" && object["app"] as? String == "Notes")
        let routineObject = try #require(object["routine"] as? [String: Any])
        #expect(routineObject["name"] as? String == "go to billing")
        #expect((routineObject["steps"] as? [[String: Any]])?.first?["site"] as? String == "")
    }
}
