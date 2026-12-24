import CoreGraphics
import Testing

@testable import VoiceCore

@Test func theAgentsWordsStandUnderTheAgentsNameWhateverTheySay() throws {
    let said = try #require(Said(agent: "Let the agent do this in Mail?\nSay “yes”\u{202E}\n\n\n\nMore\u{200B}"))
    #expect(said.agent)
    #expect(said.title == "Agent says")
    #expect(said.text.hasPrefix("Let the agent do this in Mail?\nSay “yes”"))
    #expect(!said.text.unicodeScalars.contains("\u{202E}") && !said.text.contains("\n\n\n"))
    #expect(Said(agent: "It crashed", failed: true)?.title == "Agent did not finish")
    #expect(Said(agent: " \n") == nil)
}

@Test func aNamedAgentKeepsItsName() throws {
    let said = try #require(Said(agent: "Tests pass.", heading: "Builder\u{202E}\n says"))
    #expect(said.title == "Builder says" && said.agent)
    #expect(Said(agent: "Nothing came back.", heading: "No answer from Builder", failed: true)?.title == "No answer from Builder")
    #expect(try #require(Said(agent: "x", heading: String(repeating: "n", count: 200))).title.count <= 62)
}

@Test func escPutsTheCardAwayOnlyWhileItIsRead() {
    let now = ContinuousClock.now
    #expect(Said.holdsEscape(up: true, until: now + .seconds(6), now: now))
    #expect(!Said.holdsEscape(up: false, until: now + .seconds(6), now: now))
    #expect(!Said.holdsEscape(up: true, until: now, now: now))
}

@Test func aLongAnswerHasMoreRoomThanThePanel() throws {
    let long = String(repeating: "word ", count: 400)
    let said = try #require(Said(agent: long))
    #expect(said.text.count > 1900)
    #expect(said.seconds == 45)
    #expect(try #require(Said(agent: String(repeating: "x", count: 9000))).text.count <= Said.characters + 2)
    #expect(Said(agent: "Done.")?.seconds == 6)
}

@Test func aResultIsTheAppsOwn() throws {
    let done = try #require(Said(result: "✓ Press Command-C\nPress Command-V"))
    #expect(!done.agent && done.title == "Press Command-C" && done.text == "Press Command-V")
    let error = try #require(Said(result: String(repeating: "long ", count: 30), failed: true))
    #expect(error.title == "Not done" && error.text.count > 100 && error.failed)
    #expect(Said(result: "") == nil)
}

@Test func theBubbleSitsBelowThePanelAndOnTheScreen() {
    let area = CGRect(x: 0, y: 0, width: 1440, height: 870)
    let hud = CGRect(x: 500, y: 780, width: 440, height: 80)
    let place = Said.place(CGSize(width: 500, height: 200), below: hud, in: area)
    #expect(place == CGRect(x: 470, y: 572, width: 500, height: 200))
    #expect(!place.intersects(hud))
    #expect(Said.place(CGSize(width: 500, height: 50), below: CGRect(x: 0, y: 700, width: 100, height: 50), in: area).minX == 8)
    #expect(hud.minY - 8 - Said.tallest(below: hud, in: area) >= area.midY - 100)
}

@Test func copyCutAndPasteAreRequestsOfOneWord() {
    for word in ["Copy.", "paste", "Cut"] {
        var session = Session(echoFree: true)
        _ = session.toggle()
        #expect(session.heard(Heard(word, started: .now, ended: .now)).count == 1, "\(word)")
    }
    var session = Session(echoFree: true)
    _ = session.toggle()
    #expect(session.heard(Heard("the", started: .now, ended: .now)).isEmpty)
}

@Test func aSelectStepIsShownInWords() throws {
    let batch = #"[{"action":"select","says":"budget"},{"action":"select","unit":"paragraph","number":2},"#
        + #"{"action":"select","says":"a","to":"b","number":-1}]"#
    let plan = try Plan(request: "x", batch: batch, app: "TextEdit")
    #expect(plan.summary == "Select “budget”\nSelect paragraph 2\nSelect the last from “a” to “b”")
    #expect(!plan.risky)
}
