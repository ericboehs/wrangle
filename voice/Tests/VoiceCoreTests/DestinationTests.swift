import Testing
@testable import VoiceCore

@Test func exactControlOrRiskPreventsOpeningBySound() throws {
    let batch = #"[{"action":"open","app":"Inbox"}]"#
    let plan = try Plan(request: "open Inbox", batch: batch, app: "Garden", bundle: "example.garden")
    #expect(plan.control(in: ["Inbox!"]) == "click \"Inbox\"")
    #expect(plan.control(in: ["Inbox Rules"]) == nil)
    #expect(plan.arguments(allowing: []).contains("--by-sound"))
    let risk = try Plan(request: "delete, no, open Inbox", batch: batch, app: "Garden")
    #expect(!risk.arguments(allowing: []).contains("--by-sound"))
    #expect(plan.report("Heard “Inbox”, opened “Inkbox”\nopen ok") == "✓ Heard “Inbox”, opened “Inkbox”")
}

@Test func literalAddress() throws {
    let request = "Go to the URL bar and type green dot com"
    #expect(spoken(request) == request)
    let plan = try Plan(request: request, batch: #"[{"action":"address","text":"green dot com"}]"#, app: "Safari")
    #expect(plan.summary == "Type “green dot com” in the address bar")
    #expect(!plan.arguments(allowing: []).contains("--by-sound"))
    #expect(plan.clickInstead == nil)
}
