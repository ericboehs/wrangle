import Testing
@testable import VoiceCore

@Test func directWords() {
    for words in ["enough", "halt", "hold up", "scratch that", "ignore that"] {
        #expect(Session.stops(words))
        #expect(!Session.stops("good " + words))
        #expect(Continuation.after("Open Orchard", words) == words)
    }
    #expect(DirectWords.pointer("Move the mouse to the menu bar") == "menu bar")
    #expect(DirectWords.pointer("Move the mouse to the bottom left corner") == "bottom left corner")
    #expect(DirectWords.pointer("Move the mouse to the top and click") == nil)
    #expect(DirectWords.otherWindow("Switch to the other Orchard window", app: "Orchard"))
    #expect(!DirectWords.otherWindow("Switch to the other Orchard window", app: "Canvas"))
    #expect(DirectWords.otherWindow("next window", app: "Canvas"))
    #expect(DirectWords.destination("Open Orchard, go to the Blue River tab.")?.row == "the Blue River tab")
    #expect(DirectWords.destination("Open Orchard and go to Forest and delete") == nil)
    #expect(DirectWords.row("the Blue River tab", in: ["Blue River", "The Blue River tab"]) == .one("The Blue River tab"))
    #expect(DirectWords.row("the Blue River tab", in: ["Blue River"]) == .one("Blue River"))
    #expect(DirectWords.row("the Blue River tab", in: ["Blue River", "Blue River"]) == .several)
    #expect(DirectWords.row("the Blue River tab", in: ["Forest"]) == .none)
    #expect(DirectWords.name("the Blue River tab") == "Blue River")
    #expect(DirectWords.name("Tab notes") == "Tab notes")
    var session = Session()
    _ = session.toggle()
    func hear(_ words: String) -> [Session.Effect] {
        session.heard(Heard(words, started: .now, ended: .now), followUps: true)
    }
    #expect(hear("more").isEmpty)
    #expect(hear("refresh") == [.act("refresh", answering: false)])
    session.finished()
    let wheel = try! Plan(request: "scroll up half a page", batch: #"[{"action":"wheel","to":"up","by":0.5}]"#, app: "Canvas")
    for phrase in ["keep scrolling", "some more", "scroll some more", "more", "scroll up some more"] {
        session.scrolled(wheel, bundle: "")
        #expect(hear(phrase) == [.act("scroll up half a page", answering: false)])
        session.finished()
    }
    session.scrolled(wheel, bundle: "")
    #expect(hear("a bit more") == [.act("scroll up a little", answering: false)])
    session.finished()
    #expect(hear("more").isEmpty)
    _ = hear("Open Orchard and go to Blue River.")
    _ = session.delegate()
    #expect(hear("tab").isEmpty)
    #expect(!hear("no, Red River").isEmpty)
}
