import Foundation
import Testing
@testable import VoiceCore

@Test func workingAgentSeparatesSpeechFromAuthority() throws {
    let click = #"[{"action":"click","says":"Garden"}]"#
    for words in ["no click Garden", "actually click Garden", "click it", "click there", "click the other one", "click that", "click Garden then pause"] {
        let plan = try Plan(request: words, batch: click, app: "Leaf")
        #expect(plan.asideAction == nil, "\(words)")
    }
    for batch in [#"[{"action":"click","says":"Delete"}]"#, #"[{"action":"type","text":"hi"}]"#,
                  #"[{"action":"key","key":"super+v"}]"#, #"[{"action":"key","key":"Return"}]"#,
                  #"[{"action":"wheel"},{"action":"play"}]"#, #"[{"action":"click","says":"Garden","count":2}]"#] {
        let plan = try Plan(request: "click Garden", batch: batch, app: "Leaf")
        #expect(plan.asideAction == nil, "\(batch)")
    }
    let safe = try Plan(request: "click Garden", batch: click, app: "Leaf")
    #expect(safe.asideAction == "click")
}

@Test func oneCheckedStepOnly() throws {
    func shortcut(_ chord: String) -> [String: String] { ["key": chord] }
    let samples: [(String, String, [String: String])] = [
        ("scroll down", "wheel", [:]), ("pause that", "pause", [:]), ("hit play", "play", [:]),
        ("skip forward", "seek", [:]), ("turn it down", "volume", [:]), ("mute", "mute", [:]),
        ("unmute", "unmute", [:]), ("previous tab", "key", shortcut("ctrl+shift+Tab")),
        ("close window", "key", shortcut("super+w")), ("hide Leaf", "hide", ["app": "Leaf"]),
        ("open Orchid", "open", ["app": "Orchid"]), ("maximize", "place", ["to": "full"]),
        ("open display settings", "settings", ["to": "display"]),
        ("open garden.example", "open", ["url": "https://garden.example"])
    ]
    for (words, action, fields) in samples {
        let step = fields.merging(["action": action]) { $1 }
        let batch = String(decoding: try JSONEncoder().encode([step]), as: UTF8.self)
        let plan = try Plan(request: words, batch: batch, app: "Leaf")
        #expect(plan.asideAction == action, "\(words)")
    }
}

@Test func holdSpansPreviewDeliveryAndOtherReasons() {
    var session = Session()
    func hear(_ text: String) -> [Session.Effect] {
        session.heard(Heard(text, started: .now, ended: .now), followUps: true)
    }
    _ = session.toggle()
    _ = hear("find flowers")
    _ = session.delegate()
    _ = session.agentStarted()
    let hold = session.speechStarted()
    #expect(hold == [.hold])
    #expect(hear("open Leaf") == [.follow("open Leaf", .local)])
    #expect(hear("yes").isEmpty)
    let blocked = session.ask(.agent(1))
    #expect(!blocked)
    let after = session.followed(switchedApp: true)
    #expect(after.isEmpty && session.holding == .user)
    #expect(hear("yes").isEmpty && session.holding == .user)
    #expect(hear("continue") == [.say("continue")])
    #expect(hear("scroll down") == [.hold, .follow("scroll down", .local)])
    _ = session.microphone(busy: true)
    #expect(hear("open Leaf").isEmpty)
    let during = session.followed()
    #expect(during.isEmpty && session.holding == .call)
    _ = session.userInput()
    _ = session.microphone(busy: false)
    #expect(session.holding == .user)
    #expect(hear("wait").isEmpty)
    #expect(hear("No, the other one") == [.say("No, the other one")])
    var escape = session
    let esc = escape.escape()
    #expect(esc == [.stopAction])
    #expect(hear("stop") == [.stopAction])
}

@Test func correctionsInsideRequestsCancelTheStep() {
    for text in ["please don't send it", "please don't click that", "just don't open it", "cancel everything",
                 "that's wrong", "never mind", "nah", "abort", "quit", "should not", "I said no", "open Leaf, never mind",
                 "please aboard", "aboard", "open Leaf nope", "scroll down nah", "please do not", "pause never", "please dont", "please undo",
                 "click Leaf cancel", "open Leaf forget it", "click Leaf nevermind", "scroll down instead", "open Leaf I meant"] {
        #expect(FollowUp(text) == .correction, "\(text)")
    }
    for text in ["You shouldn't click that", "You can't send that yet", "I didn't ask you to open Leaf", "You cannot click that",
                 "Shouldn't", "I didn't say that", "That isn't right", "That wasn't it", "Please go back", "Please start over",
                 "Forget that", "That's incorrect", "Hold on, click the second one", "You weren't meant to open Leaf", "It won't fit there",
                 "Please stop clicking on all of those buttons in that long list"] {
        #expect(FollowUp(text) == .correction, "\(text)")
        #expect(FollowUp(text.replacing("'", with: "’")) == .correction, "\(text)")
    }
    for text in ["I want the garden too", "Also add a plant to the list", "Include the front garden"] {
        #expect(FollowUp(text) != .correction, "\(text)")
    }
    for text in ["click No", "click Cancel", "pause that", "click Welcome Aboard"] {
        #expect(FollowUp(text) == .local)
    }
}

@Test @MainActor func timedStepCancelsAndWaitsForCleanup() async {
    var cleaned = false
    let result = await FollowUp.limited(to: .milliseconds(20)) {
        defer { cleaned = true }
        try? await Task.sleep(for: .seconds(5))
        return true
    }
    #expect(result == nil)
    #expect(cleaned)
    let completed = await FollowUp.limited(to: .seconds(1)) { true }
    #expect(completed == true)
}

@Test func workingSpeechReplays() throws {
    let examples: [(FollowUp, [String])] = [
        (.correction, ["Sorry, use the program not the page", "No", "Not accepted", "It isn't working so"]),
        (.agent, ["Just type it in the field", "Right click columns and", "Can you make a weather station", "Try up", "Publish that", "Can you draw a ring around the folder I need", "And then scroll to the top of that list", "Send it"]),
        (.remark, ["Do a garden", "Do la la la", "my sister and tell her greetings", "Yellow I think I enjoy it", "Previous pasture"]),
        (.heard, ["En tal", "even er some", "Swiftly"]),
        (.control, ["continue", "continue", "continue", "continue", "yes"]),
        (.local, ["click refresh", "Go to the next tab", "Next tab", "pause it", "press play", "press play", "open Leaf", "open Ivy", "We'll go to the next tab", "focus Petal", "click Branch", "click Branch"])
    ]
    #expect(examples.flatMap(\.1).count == 37)
    for (kind, words) in examples {
        for text in words { #expect(FollowUp(text) == kind, "\(text)") }
    }
    let targets = ["Orchid", "Daisy", "Iris", "Tulip", "Maple"]
    let groups: [(FollowUp, [String])] = [
        (.correction, ["No open", "Not", "Instead click", "Actually open", "Sorry I meant", "Wait click", "But choose", "I meant"]),
        (.agent, ["Also include", "And add", "Type", "Send that to", "Paste into"]),
        (.local, ["Open", "Click", "Hide", "Focus", "Launch"]),
        (.remark, ["Maybe", "Was it"])
    ]
    #expect(groups.flatMap(\.1).count * targets.count == 100)
    for (kind, prefixes) in groups {
        for prefix in prefixes {
            for target in targets {
                let text = prefix + " " + target
                #expect(FollowUp(text) == kind, "\(text)")
            }
        }
    }
}
