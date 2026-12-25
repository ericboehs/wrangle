import Foundation
import Testing

@testable import VoiceCore

private func misheard(_ request: String, app: String = "Botsun", bundle: String = "x.botsun") -> Misheard? {
    Misheard(request, app: app, bundle: bundle)
}

@Test func aRequestWithAVerbLikeClickIsTriedAsOne() throws {
    let click = try #require(misheard("Collect Study Bible"))
    #expect(click.arguments == [#"click "Study Bible""#, "--app", "Botsun", "--require-front", "--misheard", "Collect Study Bible"])
    #expect(click.plan.report("step 1 click \"Study Bible\" ok\nHeard “Collect Study Bible”, clicked “Study Bible”")
        == "✓ Heard “Collect Study Bible”, clicked “Study Bible”")
    for word in ["Clique", "Quick", "Lick", "Flick", "Cluck", "Clicked", "Clicks", "Cleric"] { #expect(misheard("\(word) Rose") != nil, "\(word)") }
    #expect(click.plan.repeats(misheard("Quick Study Bible")?.plan))
    // A group's label may be a message there.
    #expect(misheard("Collect Rose", app: "Messages", bundle: "com.apple.MobileSMS")?.arguments.contains("--no-groups") == true)
}

@Test func nothingElseIsTried() {
    for request in ["Open Rose", "Select Rose", "Close Rose", "Check Rose", "Pick Rose", "Hide Rose", "Collect", "Study", "Collect Send", "Collect Delete All", "Quick Paste", "Collect Continue",
                    "Collect my notes and put them in a list", "Collect \"Rose\"", "Collect Rose, then Lily", "Collect no", ""] {
        #expect(misheard(request) == nil, "\(request)")
    }
    #expect(misheard("Collect Rose", app: "1Password", bundle: "com.1password.1password") == nil)
    #expect(misheard("Collect Rose", bundle: "") == nil)
}

@Test func onlyAWholeNameOnTheScreenIsPressed() throws {
    let click = try #require(misheard("Collect study bible"))
    #expect(click.isAmong(["Earl", "Study Bible"]))
    for names in [[], ["Study"], ["Study Bibles"], ["My Study Bible"], ["Study Bibel"]] { #expect(!click.isAmong(names), "\(names)") }
    #expect(try !#require(misheard("Collect my notes")).isAmong(["Notes", "My Notebook"]))
}
