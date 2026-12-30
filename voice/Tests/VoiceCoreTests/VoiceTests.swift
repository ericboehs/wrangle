import Testing
import VoiceCore

@Test func closedMenuPlan() throws {
    let note = try Plan(request: "choose File > New Note", batch: #"[{"action":"choose","menu":"File","says":"New Note"}]"#, app: "Notes")
    #expect(note.summary == "Choose “File” > “New Note”")
    #expect(!note.risky)
    let remove = try Plan(request: "choose Edit > Delete", batch: #"[{"action":"choose","menu":"Edit","says":"Delete"}]"#, app: "Notes")
    #expect(remove.risky)
}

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

@Test func playbackNamesOnlyTheRequestedPlayer() throws {
    let p = try plan(#"[{"action":"pause","app":"Spotify"},{"action":"play"}]"#)
    #expect(p.summary == "Pause Spotify\nPlay")
    #expect(p.offersAgent)
    #expect(!Plan.handsOver(10, direct: true))
}

@Test func riskAndTarget() throws {
    for label in ["Move to bin", "Empty bin", "Force push", "Force-push", "Revoke", "Terminate", "Donate", "Block user",
                  "Block sender", "Block contact", "Block caller", "Block this number", "Block and report", "Book now",
                  "Reserve now", "Place bid", "Start trial", "Start free trial", "Roll back", "Clear History…", "Clear data",
                  "Wipe", "Make public", "Make private", "Transfer ownership", "DELETE", "Send now", "Buy", "Pay", "Purchase", "Remove", "Erase", "Empty", "Submit", "Post",
                  "Sign Out", "log out", "Shut Down", "Restart…", "Logout", "Check out", "Checkout",
                  "Discard", "Reset", "Move to Trash", "Reply", "Reply All", "Publish", "Repost", "Place order", "Place Order",
                  "Subscribe", "Install", "Don’t Save", "Cancel Subscription", "Cancel my free trial", "End Membership",
                  "Close Account", "Cancel Disney+ subscription", "Cancel 30-day trial", "Cancel my Apple Music family subscription", "Cancel plan", "Cancel\u{a0}subscription"] {
        let p = try plan(#"[{"action":"open","app":"Mail"},{"action":"click","says":"\#(label)"}]"#)
        #expect(p.risky, "\(label)")
    }
    for key in ["super+shift+Delete", "alt+super+BackSpace"] {
        #expect(try plan(#"[{"action":"key","key":"\#(key)"}]"#).risky)
    }
    for label in ["Blocked users", "Block", "Block quote", "Book", "Terms", "Trial balance", "Bin locations",
                  "Clear", "Quit", "Disable", "Archive", "Cancel", "Close", "Account", "Subscriptions"] {
        #expect(try !plan(#"[{"action":"click","says":"\#(label)"}]"#).risky, "\(label)")
    }
    #expect(try !plan(#"[{"action":"key","key":"super+q"}]"#).risky)
    let safe = try plan(#"[{"action":"click","says":"Sender postage payment"},{"action":"type","text":"Delete"},{"action":"key","key":"ctrl+q"},{"action":"open","url":"https://example.org"}]"#)
    #expect(!safe.risky)
    // Run only in the app the preview was made for, and only if it is still in front.
    #expect(safe.arguments == ["opaque", "--app", "Mail", "--require-front"])
    #expect(throws: (any Error).self) { try Plan(request: "x", batch: #"[{"action":"key","key":"a"}]"#, app: "") }
}

private func risky(_ steps: String, app: String, bundle: String = "") throws -> Bool {
    try Plan(request: "x", batch: "[\(steps)]", app: app, bundle: bundle).risky
}

// Return sends in a chat or a mail; Command-Return nearly anywhere; nothing else asks.
@Test func returnAsksOnlyWhereItSends() throws {
    let enter = #"{"action":"key","key":"Return"}"#, send = #"{"action":"key","key":"super+Return"}"#
    let hello = #"{"action":"type","text":"on my way"}"#
    for app in ["Messages", "Slack", "Microsoft Teams", "Mail", "Microsoft Outlook", "Discord", "\u{200E}WhatsApp", "Signal",
                "Telegram", "Telegram Desktop"] {
        #expect(try risky("\(hello),\(enter)", app: app), "\(app)")
        #expect(try risky(send, app: app), "\(app)")
        #expect(try risky(#"{"action":"type","text":"hi\n"}"#, app: app), "\(app)")
        #expect(try risky(#"{"action":"type","text":"hi\\n"}"#, app: app), "\(app)")
        #expect(try !risky(hello, app: app), "\(app)")
        #expect(try !risky(#"{"action":"key","key":"shift+Return"}"#, app: app), "\(app)")
        #expect(try risky(#"{"action":"open","app":"\#(app)"},\#(enter)"#, app: "Finder"), "\(app)")
    }
    // By bundle id, whatever the language.
    #expect(try risky(enter, app: "Nachrichten", bundle: "com.apple.MobileSMS"))
    for app in ["Safari", "TextEdit", "Notes", "Finder", "Calculator", "Airmail Notes"] {
        #expect(try !risky("\(hello),\(enter)", app: app), "\(app)")
        #expect(try !risky(#"{"action":"type","text":"hi\n"}"#, app: app), "\(app)")
    }
    #expect(try risky(send, app: "Safari"))
    #expect(try !risky(send, app: "TextEdit"))
    #expect(try !risky(send, app: "Notizen", bundle: "com.apple.Notes"))
    // The app the plan opens counts from there on, not before.
    #expect(try !risky(#"{"action":"open","app":"Notes"},\#(enter)"#, app: "Messages"))
    #expect(try risky(#"\#(enter),{"action":"open","app":"Notes"}"#, app: "Messages"))
}

// What approves, sends or may press a button asks in the Claude and ChatGPT apps, and only there; moving around never.
@Test func aiAppsAskBeforeAnApproval() throws {
    let click = { (label: String) in #"{"action":"click","says":"\#(label)"}"# }
    let key = { (combo: String) in #"{"action":"key","key":"\#(combo)"}"# }
    for (app, bundle) in [("Claude", ""), ("ChatGPT", ""), ("chat GPT", ""), ("Chat G.P.T.", ""), ("Codex", ""),
                          ("X", "com.anthropic.claudefordesktop"), ("X", "com.openai.chat"), ("X", "com.openai.codex")] {
        for label in ["Approve", "Run", "Run tests", "Yes", "Continue", "Always allow", "Allow once", "OK", "Try again", "Send"] {
            #expect(try risky(click(label), app: app, bundle: bundle), "\(app): \(label)")
        }
        for combo in ["space", "Return", "super+Return", "1", "y"] {
            #expect(try risky(key(combo), app: app, bundle: bundle), "\(app): \(combo)")
        }
        #expect(try risky(#"{"action":"type","text":"1"}"#, app: app, bundle: bundle))
        for free in [click("New chat"), click("Wrangle icon"), click("Settings"), key("Tab"), key("Escape"), key("Down"),
                     key("super+n"), key("super+1"), key("shift+Return"), #"{"action":"type","text":"yes run it"}"#,
                     #"{"action":"wheel","to":"down"}"#] {
            #expect(try !risky(free, app: app, bundle: bundle), "\(app): \(free)")
        }
    }
    for free in [click("Run"), click("Continue"), click("Yes"), key("space"), key("1")] {
        #expect(try !risky(free, app: "Safari"), "\(free)")
        #expect(try risky(#"{"action":"open","app":"Claude"},\#(free)"#, app: "Safari"), "\(free)")
    }
}

@Test func roomForTheLargestBufferTheMicrophoneHandsOver() {
    #expect(Microphone.room(device: nil, unit: nil) == 4096)
    #expect(Microphone.room(device: 512, unit: 4096) == 4096)
    #expect(Microphone.room(device: 8192, unit: nil) == 8192)
    #expect(Microphone.room(device: 8192, unit: 16384) == 16384)
    #expect(Microphone.room(device: .max, unit: nil) == 65_536)
}

@Test func questionsSayWhenASpokenYesDoesNotCount() {
    #expect(keys("ctrl+option+space") == "⌃⌥Space")
    #expect(keys("cmd+shift+j") == "⌘⇧J")
    // Its keys say how to answer; words only when a spoken yes would not count.
    #expect(Hint.question(spoken: true).isEmpty)
    #expect(Hint.question(spoken: true, sound: .playing("Safari Graphics and Media"))
        == "Safari is playing sound, so a spoken yes does not count.")
    #expect(Hint.question(spoken: false, sound: .playing("Music")).isEmpty)
    #expect(Hint.refused(.playing("Music")) == "Your yes did not count: Music was playing sound.")
    #expect(Hint.refused(.unknown).contains("may have been"))
    // SoundSource's helper keeps an output open in silence. A player is still seen by itself.
    #expect(Sound.passesOn("com.rogueamoeba.arkaudiod") && Sound.passesOn("com.bearisdriving.BGM.App"))
    #expect(!Sound.passesOn("com.apple.Music") && !Sound.passesOn("com.rogueamoeba.farrago") && !Sound.passesOn(nil))
    // The key for yes is never the one that ends the session.
    #expect(yesChord(besides: "ctrl+option+space") == "ctrl+option+y")
    #expect(yesChord(besides: "option+control+y") == "ctrl+option+cmd+y")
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

@Test func scrollAmountsInWords() throws {
    let p = try plan(#"[{"action":"wheel","to":"up","by":0.2},{"action":"wheel","to":"down","by":0.5},{"action":"wheel","to":"down","by":1},{"action":"wheel","to":"down","by":2}]"#)
    #expect(p.summary == "Scroll up a little\nScroll down half a page\nScroll down one page\nScroll down 2 pages")
    #expect(!p.risky)
}

@Test func scrollNotesArePlainAndDoNotMarkAClickUnproven() throws {
    let p = try plan(#"[{"action":"wheel","to":"bottom"}]"#)
    for end in ["top", "bottom"] {
        for (note, sentence) in [("Already at the \(end)", "Already at the \(end)."),
                                 ("could not verify the \(end)", "Could not verify the \(end).")] {
            let line = "step 1 scroll \(end) ok, \(note)"
            #expect(p.report(line) == sentence)
            #expect(!Plan.unproven(line))
        }
    }
    #expect(p.report("step 1 scroll up ok, but nothing moved") == "Nothing moved.")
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

@Test func agentProtocolLines() {
    #expect(AgentMessage(#"{"type":"step","text":"Act: click \"Send\""}"#) == .step(#"Act: click "Send""#))
    #expect(AgentMessage(#"{"type":"ask","id":2,"question":"q","detail":"d"}"#) == .ask(id: 2, question: "q", detail: "d"))
    #expect(AgentMessage(#"{"type":"done","text":"{\"type\":\"ask\",\"id\":1}"}"#) == .done(#"{"type":"ask","id":1}"#))
    #expect(AgentMessage(#"{"type":"failed","text":"x"}"#) == .failed("x"))
    #expect(AgentMessage(#"{"type":"problem","text":"x"}"#) == .problem("x"))
    #expect(AgentMessage("Tap to send") == .other("Tap to send"))
    #expect(AgentMessage(#"{"type":"ask","question":"no id"}"#) == .other(#"{"type":"ask","question":"no id"}"#))
    #expect(AgentReply.answer(2, yes: true).line == #"{"id":2,"type":"answer","yes":true}"# + "\n")
    #expect(AgentReply.say("a \"b\"\nc").line == #"{"text":"a \"b\"\nc","type":"say"}"# + "\n")
    #expect(AgentReply.say("hit play", app: "com.apple.Safari").line
        == #"{"app":"com.apple.Safari","text":"hit play","type":"say"}"# + "\n")
    #expect(AgentReply.hold.line == #"{"type":"hold"}"# + "\n")
    let addressed = AgentMessage.addressed(#"{"type":"done","request":7,"text":"x"}"#)
    #expect(addressed.request == 7 && addressed.message == .done("x"))
    #expect(AgentMessage.addressed("noise").request == nil)
    // The agent could not start at all: about no request.
    let missing = AgentMessage.addressed(#"{"type":"failed","text":"Cannot run pi"}"#)
    #expect(missing.request == nil && missing.message == .failed("Cannot run pi"))
    #expect(AgentReply.request(7, "no, the \"other\" one", app: "Mail").line
        == #"{"app":"Mail","id":7,"text":"no, the \"other\" one","type":"request"}"# + "\n")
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

@Test func aClickThatDescribesKeepsItsWords() throws {
    for said in ["click the first link", "click the second Add to Cart button", "click the one with the gear button",
                 "click the button that opens the menu"] {
        #expect(clean(said + ".") == said)
    }
    #expect(clean("Click the Last Name link") == "click Last Name")
    #expect(clean("Click the Sign in with Apple button") == "click Sign in with Apple")
    let plan = try Plan(request: "r", batch: #"[{"action":"click","says":"Buy","number":2},{"action":"click","says":"a","number":-1}]"#, app: "Safari")
    #expect(plan.summary == "Click #2 “Buy”\nClick the last “a”" && plan.risky)
}

@Test func onlyAClickThatFoundNothingToClickGoesOnToTheAgent() {
    #expect(Plan.handsOver(7, direct: true))
    #expect(!Plan.handsOver(7, direct: false))
    for status: Int32 in [0, 1, 2, 4, 5] { #expect(!Plan.handsOver(status, direct: true)) }
}

@Test func theMouseDoesAClickThatNothingShowedToHaveWorked() throws {
    #expect(Plan.clicking(mouse: false, trace: false).isEmpty)
    #expect(Plan.clicking(mouse: true, trace: true) == ["WRANGLE_DIRECT_PRESS": "0", "WRANGLE_CLICK_TRACE": "1"])
    let batch = #"[{"action":"click","says":"Rose"}]"#
    let plan = try Plan(request: "click Rose", batch: batch, app: "Botsun")
    #expect(try plan.repeats(Plan(request: "click on Rose", batch: batch, app: "Botsun")))
    #expect(try !plan.repeats(Plan(request: "click Rose", batch: batch, app: "Mail")) && !plan.repeats(nil))
    #expect(Plan.unproven("step 1 click \"Rose\" ok, but nothing on the screen changed"))
    #expect(Plan.unproven("step 1 click \"Rose\" ok, but the list does not show it as selected"))
    #expect(!Plan.unproven("step 1 click \"Rose\" ok"))
}

@Test func theWayOfAClickIsForTheTraceAlone() throws {
    let (output, ways) = Plan.traced("way: press, read 90 ms\nstep 1 click \"Rose\" ok")
    #expect(ways == ["way: press, read 90 ms"])
    let plan = try Plan(request: "click Rose", batch: #"[{"action":"click","says":"Rose"}]"#, app: "Botsun")
    #expect(plan.report(output) == "✓ Click “Rose”")
}

@Test func aNameNoAppHasIsLookedForOnTheScreen() throws {
    func plan(_ request: String, _ batch: String, said: String? = nil) throws -> Plan {
        try Plan(request: request, batch: batch, app: "Safari", bundle: "com.apple.Safari", said: said)
    }
    let billing = #"[{"action":"open","app":"billing"}]"#
    #expect(try plan("Go to billing", billing).clickInstead == "click \"billing\"")
    #expect(try plan("Can you open billing", billing).clickInstead == "click \"billing\"")
    // Only an app can be launched, and with more to do the agent sees the whole of it.
    #expect(try plan("Launch billing", billing).clickInstead == nil)
    #expect(try plan("go to billing and scroll down", #"[{"action":"open","app":"billing"},{"action":"wheel","to":"down"}]"#).clickInstead == nil)
    #expect(try plan("go to github.com", #"[{"action":"open","url":"https://github.com"}]"#).clickInstead == nil)
    #expect(try plan("hide billing", #"[{"action":"hide","app":"billing"}]"#).clickInstead == nil)

    // The click asks as any other does, goes by the words as heard, and keeps what was said for the agent.
    let click = try plan("click \"billing\"", #"[{"action":"click","says":"billing"}]"#, said: "Go to billing")
    #expect(click.said == "Go to billing")
    #expect(!click.risky)
    #expect(!click.arguments(allowing: []).contains("--by-sound"))
    #expect(try plan("click billing", #"[{"action":"click","says":"billing"}]"#).arguments(allowing: []).contains("--by-sound"))
    #expect(try plan("click \"delete account\"", #"[{"action":"click","says":"delete account"}]"#, said: "go to delete account").risky)
}
