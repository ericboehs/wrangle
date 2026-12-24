import Foundation
import Testing

@testable import VoiceCore

/// The Mac tool asks first about a button in a system dialog, which only it can see.
@Test func theMacToolsQuestionIsReadAndAnsweredWordForWord() throws {
    let plan = try Plan(request: "click continue", batch: #"[{"action":"click","says":"continue"}]"#, app: "Safari")
    #expect(!plan.risky)
    let reasons = try #require(Plan.reasons("noise\nAsks: [\"it presses \\\"Continue\\\" (#a1)\"]"))
    #expect(reasons == [#"it presses "Continue" (#a1)"#])
    #expect(plan.arguments(allowing: reasons) == plan.arguments + ["--allow-ask", reasons[0]])
    #expect(plan.arguments(allowing: []) == plan.arguments)
    for bad in ["", "Asks: []", "Asks: nonsense", "step 1 ok"] { #expect(Plan.reasons(bad) == nil) }
}

@Test func aYesRunsItAndEscDoesNot() throws {
    let plan = try Plan(request: "click continue", batch: #"[{"action":"click","says":"continue"}]"#, app: "Safari")
    let ask = Ask.waive(plan, ["why"])
    for yes in [true, false] {
        var session = Session()
        let now = ContinuousClock.now
        _ = session.toggle(now: now)
        _ = session.heard(Heard("click continue", started: now, ended: now + .seconds(1)))
        let asked = session.ask(ask, now: now)
        #expect(asked)
        let effects = yes ? session.confirm(now: now + .seconds(2)) : session.escape()
        #expect(effects.contains(.answer(ask, yes: yes)))
        #expect(session.phase == (yes ? .working(.local) : .listening))
    }
}
