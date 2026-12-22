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

private func plan(_ batch: String) throws -> Plan { try Plan(request: "opaque", batch: batch) }

@Test func riskAndTarget() throws {
    for label in ["DELETE", "Send now", "Buy", "Pay", "Purchase", "Remove", "Erase", "Empty", "Submit", "Post",
                  "Sign Out", "log out", "Shut Down", "Restart…"] {
        let p = try plan(#"[{"action":"open","app":"Mail"},{"action":"click","says":"\#(label)"}]"#)
        #expect(p.risky)
        #expect(p.flag == "--here")
    }
    for key in ["super+q", "super+shift+Delete", "alt+super+BackSpace"] {
        let p = try plan(#"[{"action":"key","key":"\#(key)"}]"#)
        #expect(p.risky)
        #expect(p.flag == "--front")
    }
    let safe = try plan(#"[{"action":"click","says":"Sender postage payment"},{"action":"type","text":"Delete"},{"action":"key","key":"ctrl+q"},{"action":"open","url":"https://example.org"}]"#)
    #expect(!safe.risky)
    #expect(safe.flag == "--front")
}

@Test func stepsInWords() throws {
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
        let result = session.fallback("request", status: Int32(code), enabled: enabled, dry: dry)
        #expect(result == nil && session == .running)
    }
    for delay in [0, 7, 8] {
        session = .running
        let deadline = session.fallback("request", status: 2, enabled: true, dry: false, now: now)
        #expect(deadline == now + .seconds(8))
        #expect(session == .asking("request", until: now + .seconds(8)))
        if delay == 0 { session.cancel() } else { _ = session.press(now: now + .seconds(delay)) }
        if delay == 7 {
            #expect(session == .agent("request"))
            _ = session.release()
            #expect(session == .agent("request"))
            _ = session.press()
        }
        #expect(session == .idle)
    }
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
    #expect(session == .listening)
    let started = session.release()
    #expect(started && session == .running)
    _ = session.press()
    #expect(session == .running)
    session.preview(p, now: now)
    #expect(session == .confirming(p, until: now + .seconds(8)))
    session.cancel()
    #expect(session == .idle)
    _ = session.press()
    session.cancel()
    let released = session.release()
    #expect(!released)
    for delay in [8, 7] {
        _ = session.press()
        _ = session.release()
        session.preview(p, now: now)
        let approved = session.press(now: now + .seconds(delay))
        #expect(approved == (delay == 8 ? nil : p))
        #expect(session == (delay == 8 ? .idle : .running))
    }
}
