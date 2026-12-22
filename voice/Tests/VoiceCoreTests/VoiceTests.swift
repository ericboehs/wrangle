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
                  "Sign Out", "log out", "Shut Down", "Restart…", "Logout", "Check out", "Checkout", "Clear History…",
                  "Archive", "Discard", "Reset", "Move to Trash"] {
        let p = try plan(#"[{"action":"open","app":"Mail"},{"action":"click","says":"\#(label)"}]"#)
        #expect(p.risky, "\(label)")
    }
    for key in ["super+q", "super+shift+Delete", "alt+super+BackSpace"] {
        #expect(try plan(#"[{"action":"key","key":"\#(key)"}]"#).risky)
    }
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
            do { let r = session.press(); #expect(r == .stop) }
        }
        #expect(session == .idle)
    }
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
