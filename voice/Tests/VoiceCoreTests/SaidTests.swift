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

@Test func theIconStaysWhereItIsWhateverTheBubbleSays() {
    let area = CGRect(x: 0, y: 0, width: 1440, height: 870)
    let small = Talk.place(CGSize(width: 130, height: 60), in: area), large = Talk.place(CGSize(width: 480, height: 300), in: area)
    #expect(small.minX == 480 && large.minX == 480)
    #expect(small.maxY == 864 && large.maxY == 864)
    // A screen too narrow for it, and one beside the main one.
    #expect(Talk.place(CGSize(width: 480, height: 60), in: CGRect(x: 0, y: 0, width: 400, height: 800)).minX == 8)
    #expect(area.offsetBy(dx: -1440, dy: 200).contains(Talk.place(CGSize(width: 480, height: 60), in: area.offsetBy(dx: -1440, dy: 200))))
    // The lower part of the screen stays the user's.
    #expect(864 - Talk.tallest(in: area) >= area.height * 0.35)
}

@Test func aQuestionIsOneSentence() {
    let ask = "Let the agent do this in Notes?"
    let delete = Talk.question(ask, detail: "Click “Delete”\nWhy ask: it picks \"Delete\" in a menu (#5509f0)")
    #expect(delete.words == "Click “Delete” in Notes?" && delete.more == "It picks \"Delete\" in a menu")
    // What the question says already is not said again; a text that reads otherwise is.
    let why = "Why ask: the label may send, delete or buy; the text and control there read \"Delete\" (#c2444a); it picks \"Delete\" in a menu (#9eb20c)"
    #expect(Talk.question(ask, detail: "Click “Delete”\n" + why).more == "This may send, delete or buy something.")
    #expect(Talk.question(ask, detail: "Click “Pin”\nWhy ask: it picks \"Pin\" in a menu (#9eb20c)").more == "It picks \"Pin\" in a menu")
    let other = Talk.question(ask, detail: "Click “Move”\n" + why).more
    #expect(other.contains("the text and control there read \"Delete\"") && other.contains("it picks \"Delete\" in a menu"))
    #expect(Talk.question(ask, detail: "Click “D.*”\n" + why).more.contains("read \"Delete\""))
    // Whatever does not fit is shown whole, as it came: never less than what will be done.
    for detail in ["Type exactly “a\nb”\nWhy ask: it submits", String(repeating: "x", count: 91) + "\nWhy ask: long", "Click “Send”", "",
                   "Click “Send”\nWhy ask: a\nb", "Click “Cancel” in Notes? Nothing is sent. “”\nWhy ask: it says Send",
                   "Click “Cancel\" in Notes”\nWhy ask: x"] {
        let same = Talk.question(ask, detail: detail)
        #expect(same.words == ask && same.more == detail, "\(detail)")
    }
    #expect(Talk.question("Ask the agent?", detail: "“x”\nIt looks.") == ("Ask the agent?", "“x”\nIt looks."))
}

@Test func theAgentsStepsReadPlainly() {
    #expect(Talk.step("Act: click \"New Note\"") == "Click “New Note”…")
    #expect(Talk.step("Looking…") == "Looking…")
    #expect(Talk.step("Act: open Notes") == "Open Notes…")
    #expect(Talk.step("") == "Working…" && Talk.step("Act: ") == "Working…")
    #expect(Talk.step("Act: type \"" + String(repeating: "a", count: 300) + "\"").count < 120)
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
