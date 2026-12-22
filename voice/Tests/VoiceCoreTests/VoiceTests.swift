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
