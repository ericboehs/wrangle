import Testing
@testable import VoiceCore

@Test func liveWords() throws {
    func plan(_ request: String, _ batch: String) throws -> Plan {
        try Plan(request: request, batch: batch, app: "Canvas", bundle: "example.canvas")
    }
    let opening = try plan("go to rows", #"[{"action":"open","app":"rows"}]"#)
    let click = try opening.clicking("click \"rows\"", batch: #"[{"action":"click","says":"rows"}]"#)
    #expect(click.asideAction == "click")
    #expect(click.arguments(allowing: []).contains("--by-sound"))
    let risky = try opening.clicking("click Delete", batch: #"[{"action":"click","says":"Delete"}]"#)
    #expect(risky.asideAction == nil)
    #expect(!risky.arguments(allowing: []).contains("--by-sound"))
    #expect(try plan("Alright, command too", #"[{"action":"key","key":"super+2"}]"#).asideAction == "key")
    #expect(FollowUp("command line") != .local)
    #expect(FollowUp("good morning") != .local)
    #expect(FollowUp("good meadow") == .local)
    #expect(FollowUp("command one, no two") == .correction)
    #expect(SpecialName.close("Close Meadow.") == "Meadow")
    #expect(SpecialName.close("close enough") == nil)
    #expect(SpecialName.close("close Meadow and stop") == nil)
    #expect(!SpecialName.canClose(active: false, windows: 2))
    #expect(SpecialName.canClose(active: true, windows: 2))
    #expect(SpecialName.canClose(active: false, windows: 1))
    #expect(!SpecialName.canClose(active: true, windows: 0))
    #expect(SpecialName.good("Good Meadow") == "Meadow")
    #expect(SpecialName.good("Good morning") == nil)
    #expect(SpecialName.good("Good delete") == nil)
}
