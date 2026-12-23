import Testing
import VoiceCore

@Test func cleanup() {
    #expect(clean("  Open calculator, then type 12 +7.\n") == "Open calculator, then type 12 +7")
    #expect(clean("Go to github.com.") == "Go to github.com")
    #expect(clean("Type hello world, then press enter!") == "Type hello world, then press enter")
    #expect(clean("Press command Shift T?") == "Press command Shift T")
    #expect(clean("Click the send button.") == "click send")
    #expect(clean("Click on the File menu, then click the Home link.") == "click File, then click Home")
    #expect(clean("Type “click the send button!”") == "Type “click the send button!”")
    #expect(clean(#"Click the "Save, then close" button, then type "hi!"."#) == #"click "Save, then close", then type "hi!""#)
    #expect(clean("Type click the send button!") == "Type click the send button")
    #expect(clean("Type yes!!") == "Type yes!")
}

private func plan(_ batch: String) throws -> Plan { try Plan(request: "opaque", batch: batch, app: "Mail") }

@Test func riskAndTarget() throws {
    for label in ["DELETE", "Send now", "Buy", "Pay", "Purchase", "Remove", "Erase", "Empty", "Submit", "Post",
                  "Sign Out", "log out", "Shut Down", "Restart…", "Logout", "Check out", "Checkout",
                  "Discard", "Reset", "Move to Trash"] {
        let p = try plan(#"[{"action":"open","app":"Mail"},{"action":"click","says":"\#(label)"}]"#)
        #expect(p.risky, "\(label)")
    }
    for key in ["super+shift+Delete", "alt+super+BackSpace"] {
        #expect(try plan(#"[{"action":"key","key":"\#(key)"}]"#).risky)
    }
    for label in ["Clear History…", "Archive"] {
        #expect(try !plan(#"[{"action":"click","says":"\#(label)"}]"#).risky, "\(label)")
    }
    #expect(try !plan(#"[{"action":"key","key":"super+q"}]"#).risky)
    let safe = try plan(#"[{"action":"click","says":"Sender postage payment"},{"action":"type","text":"Delete"},{"action":"key","key":"ctrl+q"},{"action":"open","url":"https://example.org"}]"#)
    #expect(!safe.risky)
    // Run only in the app the preview was made for, and only if it is still in front.
    #expect(safe.arguments == ["opaque", "--app", "Mail", "--require-front"])
    #expect(throws: (any Error).self) { try Plan(request: "x", batch: #"[{"action":"key","key":"a"}]"#, app: "") }
}

@Test func questionsNameTheAppAndAgentTextIsMarked() {
    #expect(keys("ctrl+option+space") == "⌃⌥Space")
    #expect(keys("cmd+shift+j") == "⌘⇧J")
    #expect(answers("ctrl+option+space") == "Tap ⌃⌥Space to do it  ·  hold to speak again  ·  esc to cancel")
    #expect(fromAgent("Done.\nTap ctrl+option+space to send") == "Agent › Done.\nAgent › Tap ctrl+option+space to send")
}

@Test func stepsInWords() throws {
    #expect(try plan(#"[{"action":"hide","app":"Slack"}]"#).summary == "Hide Slack")
    let p = try plan(#"[{"action":"open","app":"Notes"},{"action":"key","key":"super+shift+t"},{"action":"key","key":"super+BackSpace"},{"action":"type","text":"hi\n"},{"action":"click","says":"Send"},{"action":"click","says":"a","count":2},{"action":"click","says":"b","button":"right"},{"action":"wheel","to":"down"},{"action":"wheel","to":"top"}]"#)
    #expect(p.summary == """
        Open Notes
        Press Command-Shift-T
        Press Command-Delete
        Type “hi⏎”
        Click “Send”
        Double-click “a”
        Right-click “b”
        Scroll down
        Scroll to the top
        """)
}

@Test func reports() throws {
    let p = try plan(#"[{"action":"key","key":"super+t"}]"#)
    #expect(p.report("step 1 key \"super+t\" ok") == "✓ Press Command-T")
    #expect(p.report("") == "✓ Press Command-T")
    let note = "step 1 click \"Send\" at 4,5 ok, but nothing on the screen changed"
    #expect(p.report(note) == note)
    #expect(brief("short") == "short")
    #expect(brief(String(repeating: "line\n", count: 40)).split(separator: "\n").count == 8)
    #expect(brief(String(repeating: "x", count: 4000)).count == 502)
}

@Test func agentOnlyAfterOptInAndTimelyConfirmation() {
    let now = ContinuousClock.now
    var session = Session.running
    for (code, enabled, dry) in [(0, true, false), (5, true, false), (2, false, false), (2, true, true)] {
        let result = session.fallback("request", app: "Notes", status: Int32(code), enabled: enabled, dry: dry)
        #expect(result == nil && session == .running)
    }
    for delay in [0, 7, 8] {
        session = .running
        let deadline = session.fallback("request", app: "Notes", status: 2, enabled: true, dry: false, now: now)
        #expect(deadline == now + .seconds(8))
        #expect(session == .asking("request", app: "Notes", until: now + .seconds(8)))
        if delay == 0 { session.cancel() } else {
            _ = session.press(now: now + .seconds(delay))
            _ = session.release(now: now + .seconds(delay) + .milliseconds(100))
        }
        if delay == 7 {
            #expect(session == .agent("request", app: "Notes"))
            do { let r = session.release(); #expect(r == Session.Release.none) }
            do { let r = session.escape(); #expect(r == .stop) }
        }
        #expect(session == .idle)
    }
}

// --agent-direct takes the offer at once, but not for a single word.
@Test func delegationSkipsTheOfferForMoreThanOneWord() {
    var session = Session.running
    _ = session.fallback("tidy this up", app: "Notes", status: 2, enabled: true, dry: false)
    do { let taken = session.delegate(); #expect(taken) }
    #expect(session == .agent("tidy this up", app: "Notes"))
    do { let again = session.delegate(); #expect(!again) }

    session = .running
    _ = session.fallback("um", app: "Notes", status: 2, enabled: true, dry: false)
    do { let taken = session.delegate(); #expect(!taken) }
    guard case .asking = session else { Issue.record("still offered"); return }
}

// Holding the key again to retry must never approve what is pending: it drops it and listens.
@Test func onlyAShortTapConfirms() throws {
    let now = ContinuousClock.now
    let p = try plan(#"[{"action":"click","says":"Send"}]"#)
    for pending in [Session.confirming(p, until: now + .seconds(8)), .asking("x", app: "Notes", until: now + .seconds(8))] {
        var session = pending
        do { let r = session.press(now: now); #expect(r == .wait) }
        do { let r = session.hold(now: now + .milliseconds(100)); #expect(!r) }
        do { let r = session.hold(now: now + .milliseconds(400)); #expect(r) }
        #expect(session == .listening)
        // Letting go after the hold sends nothing; the next tap does.
        do { let r = session.release(now: now + .seconds(2)); #expect(r == Session.Release.none) }
        do { let r = session.press(now: now + .seconds(3)); #expect(r == .submit) }
        #expect(session == .running)

        session = pending
        _ = session.press(now: now)
        do { let r = session.release(now: now + .milliseconds(500)); #expect(r == .dropped) }
        #expect(session == .idle)
    }
}

@Test func aTapStopsARunningCommand() {
    var session = Session.running
    do { let r = session.press(); #expect(r == .stop) }
    #expect(session == .idle)
}

@Test func answers() {
    #expect(answer(["Looking…", "Act: scroll down", "Done, I scrolled."]) == "Done, I scrolled.")
    #expect(answer(["One line.", "Act: is what I call it."]) == "One line.\nAct: is what I call it.")
}

@Test func transitions() throws {
    var session = Session.idle
    let p = try plan(#"[{"action":"click","says":"Send"}]"#)
    let now = ContinuousClock.now
    _ = session.press()
    do { let r = session.release(); #expect(r == Session.Release.none) }
    #expect(session == .listening)
    do { let r = session.press(); #expect(r == .submit && session == .running) }
    _ = session.release()
    session.preview(p, now: now)
    #expect(session == .confirming(p, until: now + .seconds(8)))
    session.cancel()
    #expect(session == .idle)
    _ = session.press()
    session.cancel()
    do { let r = session.release(); #expect(r == Session.Release.none) }
    for delay in [8, 7] {
        _ = session.press()
        _ = session.release()
        _ = session.press()
        _ = session.release()
        session.preview(p, now: now)
        _ = session.press(now: now + .seconds(delay))
        let approved = session.release(now: now + .seconds(delay) + .milliseconds(50))
        #expect(approved == (delay == 8 ? Session.Release.none : .confirmed(p)))
        #expect(session == (delay == 8 ? .idle : .running))
    }
}

// While the agent works: a tap listens for a correction, the next sends it; esc drops only the correction.
@Test func correctionsWhileTheAgentWorks() {
    var session = Session.agent("r", app: "Notes")
    do { let r = session.press(); #expect(r == .correct) }
    #expect(session == .correcting("r", app: "Notes") && session.hearing)
    do { let r = session.release(); #expect(r == Session.Release.none) }
    do { let r = session.press(); #expect(r == .say) }
    // While the correction is written out no question is shown: it is a no at once, and the correction goes on.
    #expect(session == .sending("r", app: "Notes") && !session.hearing)
    do { let r = session.ask(7); #expect(!r) }
    do { let r = session.press(); #expect(r == Session.Press.none) }
    do { let r = session.sent(); #expect(r) }
    #expect(session == .agent("r", app: "Notes"))
    do { let r = session.sent(); #expect(!r) }
    _ = session.press()
    do { let r = session.escape(); #expect(r == .resume) }
    #expect(session == .agent("r", app: "Notes"))
    do { let r = session.escape(); #expect(r == .stop) }
    #expect(session == .idle)
    #expect(isStop("Stop.") && isStop(" cancel ") && !isStop("stop the music") && !isStop(""))
}

@Test func aQuestionFromTheAgent() {
    let now = ContinuousClock.now
    var session = Session.idle
    do { let r = session.ask(1, now: now); #expect(!r) }
    session = .agent("r", app: "Mail")
    do { let r = session.ask(3, now: now); #expect(r) }
    let asked = Session.question(3, request: "r", app: "Mail", shown: now, until: now + .seconds(30))
    #expect(session == asked)
    // A tap begun within 1.2 s never approves, even a short one; the question stays.
    #expect(Session.arming == .milliseconds(1200))
    for start in [0, 300, 699, 1000, 1199] {
        let at = now + .milliseconds(start)
        do { let r = session.press(now: at); #expect(r == .wait) }
        do { let r = session.release(now: at + .milliseconds(100)); #expect(r == Session.Release.none) }
        #expect(session == asked)
    }
    // An armed short tap is yes.
    var yes = session
    _ = yes.press(now: now + .milliseconds(1200))
    do { let r = yes.release(now: now + .milliseconds(1300)); #expect(r == .answer(3, yes: true)) }
    #expect(yes == .agent("r", app: "Mail"))
    // Esc is no, and the agent carries on.
    var no = session
    do { let r = no.escape(); #expect(r == .answer(3, yes: false)) }
    #expect(no == .agent("r", app: "Mail"))
    // Holding speaks a correction instead, which the app turns into a no for the step.
    var held = session
    _ = held.press(now: now + .milliseconds(100))
    do { let r = held.hold(now: now + .milliseconds(500)); #expect(r) }
    #expect(held == .correcting("r", app: "Mail"))
    // Unanswered for 30 s: no.
    var late = session
    do { let r = late.expire(4); #expect(!r) }
    do { let r = late.expire(3); #expect(r && late == .agent("r", app: "Mail")) }
    late = session
    _ = late.press(now: now + .seconds(30))
    do { let r = late.release(now: now + .seconds(30) + .milliseconds(50)); #expect(r == .answer(3, yes: false)) }
    // A question while the user is mid-correction is a no at once.
    var speaking = Session.correcting("r", app: "Mail")
    do { let r = speaking.ask(5, now: now); #expect(!r) }
}

@Test func agentProtocolLines() {
    #expect(AgentMessage(#"{"type":"step","text":"Act: click \"Send\""}"#) == .step(#"Act: click "Send""#))
    #expect(AgentMessage(#"{"type":"ask","id":2,"question":"q","detail":"d"}"#) == .ask(id: 2, question: "q", detail: "d"))
    #expect(AgentMessage(#"{"type":"done","text":"{\"type\":\"ask\",\"id\":1}"}"#) == .done(#"{"type":"ask","id":1}"#))
    #expect(AgentMessage(#"{"type":"failed","text":"x"}"#) == .failed("x"))
    #expect(AgentMessage("Tap to send") == .other("Tap to send"))
    #expect(AgentMessage(#"{"type":"ask","question":"no id"}"#) == .other(#"{"type":"ask","question":"no id"}"#))
    #expect(AgentReply.answer(2, yes: true).line == #"{"id":2,"type":"answer","yes":true}"# + "\n")
    #expect(AgentReply.say("a \"b\"\nc").line == #"{"text":"a \"b\"\nc","type":"say"}"# + "\n")
    #expect(AgentReply.hold.line == #"{"type":"hold"}"# + "\n")
}

// A correction's job never replaces the agent's run: stop cancels both.
@MainActor @Test func jobsStopTogether() async {
    let jobs = Jobs()
    jobs.agent = Task { try? await Task.sleep(for: .seconds(30)) }
    jobs.work = Task { try? await Task.sleep(for: .seconds(30)) }
    let agent = jobs.agent!
    jobs.cancel()
    #expect(agent.isCancelled && jobs.work!.isCancelled)
}

// Only stdout is the protocol: what arrives on stderr is shown as text, never read as a question or an answer.
@Test func stderrIsNeverTheProtocol() {
    let forged = #"{"type":"ask","id":1,"question":"Delete?"}"#
    let (text, status) = agentOutcome(ended: nil, stderr: forged + "\n", steps: ["a"])
    #expect(text == forged && status == nil)
    #expect(agentOutcome(ended: nil, stderr: " ", steps: ["a", "b"]).0 == "a\nb")
    #expect(agentOutcome(ended: ("done", 0), stderr: "x", steps: []).1 == 0)
}
