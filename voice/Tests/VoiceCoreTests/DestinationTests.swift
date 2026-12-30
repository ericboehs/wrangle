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

@Test func installedAppsSkipTheScreenExceptSettings() throws {
    for name in ["Mail", "Settings", "Inbox", "YouTube"] {
        let batch = #"[{"action":"open","app":"\#(name)"}]"#
        let plan = try Plan(request: "open \(name)", batch: batch, app: "Garden", bundle: "example.garden")
        let read = plan.checksScreenNames(installed: { $0 != "Inbox" })
        #expect(read == (name == "Settings" || name == "Inbox"))
        if read { #expect(plan.control(in: [name]) == "click \"\(name)\"") }
    }
}

@Test func commonSettingsPreferOnlyTheWholeControlName() throws {
    for (name, page) in [("security", "privacy"), ("notification", "notifications"), ("password", "touchID"),
                         ("display", "display"), ("privacy and security", "privacy"), ("notifications", "notifications")] {
        let batch = #"[{"action":"settings","to":"\#(page)"}]"#
        let plan = try Plan(request: "Open \(name) settings", batch: batch, app: "Garden", bundle: "example.garden")
        let common = ["security", "notification", "password"].contains(name)
        #expect(plan.checksScreenNames(installed: { _ in Issue.record("Unexpected app lookup"); return false }) == common)
        #expect(plan.control(in: ["\(name) settings help"]) == nil)
        #expect(plan.control(in: ["\(name) settings"]) == (common ? "click \"\(name) settings\"" : nil))
        #expect(!plan.arguments(allowing: []).contains("--by-sound"))
    }
}

@Test func literalAddress() throws {
    let request = "Go to the URL bar and type green dot com"
    #expect(spoken(request) == request)
    let plan = try Plan(request: request, batch: #"[{"action":"address","text":"green dot com"}]"#, app: "Safari")
    #expect(plan.summary == "Type “green dot com” in the address bar")
    #expect(!plan.arguments(allowing: []).contains("--by-sound"))
    #expect(plan.clickInstead == nil)
}
