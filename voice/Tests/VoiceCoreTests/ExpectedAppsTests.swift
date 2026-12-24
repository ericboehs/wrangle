import Testing
@testable import VoiceCore

@Test func whatCameOfAnAppHeardWrongly() throws {
    let open = try Plan(request: "open Botswana", batch: #"[{"action":"open","app":"Botswana"}]"#, app: "Finder")
    #expect(open.report("open \"Botsun\" ok\nHeard “Botswana”, opened “Botsun”") == "✓ Heard “Botswana”, opened “Botsun”")
    let hide = try Plan(request: "hide Botswana", batch: #"[{"action":"hide","app":"Botswana"}]"#, app: "Finder")
    #expect(hide.report("hide \"Botsun\" ok\nHeard “Botswana”, hid “Botsun”") == "✓ Heard “Botswana”, hid “Botsun”")
    let missed = #"there is no app named "Boston"; near it: "Botsun""#
    #expect(Plan.failure(missed) == missed)
}

@Test func appsToExpect() {
    let words: Set = ["note", "slack", "send", "anywhere", "team", "calendar"]
    let apps = Vocabulary.apps(["Botsun", "Notes", "botsun", "Slack", "Rex", "Pi", "T3 Code (Beta)", "Send Anywhere", "Calendar"],
                               isWord: words.contains)
    // One of three letters is too short to stand for anything by itself.
    #expect(apps == ExpectedApps(unusual: ["Botsun"], ordinary: ["Notes", "Slack", "Rex", "Calendar"]))
    // Only after a verb, so “I took some notes” stays as said.
    for phrase in ["open Botsun", "switch to Botsun", "hide Notes"] { #expect(apps.parakeet.contains(phrase)) }
    #expect(!apps.parakeet.contains("Notes") && !apps.parakeet.contains("Botsun"))
    #expect(ExpectedApps().parakeet.isEmpty)
    #expect(Vocabulary.apps((0..<500).map { "Zqxabc\($0)" }) { _ in false }.unusual.count == ExpectedApps.most)
}

@Test func applesNamesOfTheScreenAreNotPushedOut() {
    let apps = ExpectedApps(unusual: (0..<60).map { "App\($0)" }, ordinary: ["Notes"])
    let screen = Expected(unusual: (0..<60).map { "Name\($0)" }, ordinary: ["Rose"])
    #expect(screen.apple(with: apps) == screen.apple + (0..<ExpectedApps.mostForApple).map { "App\($0)" })
    #expect(Expected().apple(with: ExpectedApps(ordinary: ["Notes"])) == Vocabulary.commands + ["open Notes"])
}
