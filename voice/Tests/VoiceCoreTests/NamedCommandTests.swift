import Testing
@testable import VoiceCore

@Test func spokenAppAfterFiller() throws {
    for verb in ["open", "go to", "switch to", "focus"] {
        let plan = try Plan(request: "Okay, now \(verb) Brindle", batch: #"[{"action":"open","app":"Brindle"}]"#, app: "Lake")
        #expect(plan.arguments(allowing: []).contains("--by-sound"))
        #expect(plan.interruptsAnswer(sites: [:]))
    }
    let unsafe = try Plan(request: "Okay, open Allow", batch: #"[{"action":"open","app":"Allow"}]"#, app: "Lake")
    #expect(!unsafe.arguments(allowing: []).contains("--by-sound"))
}
