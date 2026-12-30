import Testing
@testable import VoiceCore
@testable import wrangle_voice

@MainActor @Test func aFinishedScoutReleasesLiveGuesses() async {
    let ear = Ear()
    ear.scout { nil }
    await ear.scouting?.value
    #expect(ear.scouting == nil)
}

@Test func onlyAnUninterruptedMatchingHintCanOpen() {
    var hint = OpeningHint()
    let words = "Open Glim."
    #expect(!hint.accepts(words))
    hint.live = "Open Slim"
    #expect(!hint.accepts(words))
    hint.live = "open glim"
    #expect(hint.accepts(words))
    #expect(!hint.accepts("Open Glim and"))
    #expect(!hint.accepts("Open Glim, no."))
    var opens = 0
    hint.schedule(words) { opens += 1 }
    hint.check(quiet: false)
    #expect(opens == 0)
    hint.cancel()
    hint.check(quiet: true)
    #expect(opens == 0)
    hint.schedule(words) { opens += 1 }
    hint.check(quiet: true)
    hint.check(quiet: true)
    #expect(opens == 1)
}

@Test func continuedPagesAreNotOpenedTwice() throws {
    let page = try Plan(request: "open display settings", batch: #"[{"action":"settings","to":"display"}]"#, app: "Editor")
    let site = try Plan(request: "open garden.example", batch: #"[{"action":"open","url":"https://garden.example"}]"#, app: "Editor")
    #expect(page.completedOpening(app: "Settings", bundle: "com.apple.systempreferences", browsers: []))
    #expect(site.completedOpening(app: "Viewer", bundle: "example.viewer", browsers: ["example.viewer"]))
    #expect(!site.completedOpening(app: "Editor", bundle: "example.editor", browsers: ["example.viewer"]))
}

@Test func pauseOpensOnlyTheExactWholeDestination() throws {
    let names = Opening(names: ["Atlas", "Atlas Pro", "Glim", "Display"], sites: ["garden"])
    let rules = PauseRules(links: ["my guide": "https://guide.example/start"], pages: ["display": "display"])
    func accepts(_ words: String, _ step: String, heard: String? = nil) throws -> Bool {
        let plan = try Plan(request: words, batch: "[\(step)]", app: "Editor")
        return plan.pauseName(heard ?? words, names: names, sites: ["garden": ["garden.example"]], rules: rules) != nil
    }
    let app = #"{"action":"open","app":"Glim"}"#
    #expect(try accepts("Okay, go to Glim app", app, heard: "Okay, go to Glim app!"))
    #expect(try accepts("Can you open Glim", app, heard: "Can you open Glim?"))
    #expect(try !accepts("open Glim", app, heard: "Open Atlas, no, Glim."))
    #expect(try !accepts("open Glimm", app))
    #expect(try !accepts("open Atlas", #"{"action":"open","app":"Atlas"}"#))
    #expect(try !accepts("open Display", #"{"action":"open","app":"Display"}"#))
    #expect(try accepts("open display settings", #"{"action":"settings","to":"display"}"#))
    #expect(try !accepts("open Glim on the left", app + #",{"action":"place","to":"left-half"}"#))
    #expect(try accepts("open garden.example", #"{"action":"open","url":"https://garden.example"}"#))
    #expect(try accepts("open my guide", #"{"action":"open","url":"https://guide.example/start"}"#))
    let address = #"{"action":"open","url":"https://other.example"}"#
    #expect(try accepts("open other.example", address))
    #expect(try accepts("open other dot example", address))
    #expect(try !accepts("open other", address))
    #expect(try !accepts("open other.example/start", #"{"action":"open","url":"https://other.example/start"}"#))
    #expect(try !accepts("open other.example", #"{"action":"open","url":"https://other.example/"}"#))
    #expect(try !accepts("open other.example", #"{"action":"open","url":"http://other.example"}"#))
    #expect(try !accepts("search for garden", #"{"action":"open","url":"https://garden.example"}"#))
}

@Test func pauseNeedsBothSignalsAndKeepsListening() {
    var s = Sentences()
    let quiet = [Float](repeating: 0, count: Sentences.chunk)
    _ = s.feed(quiet.map { _ in 1 }, probability: 1, at: .now)
    _ = s.watch(quiet)
    _ = s.feed(quiet, probability: 0, at: .now)
    #expect(!s.openingPause)
    _ = s.watch(Array(quiet.prefix(2 * Sentences.frame)))
    #expect(s.openingPause && s.speaking && !s.settled)
    _ = s.watch([1])
    #expect(!s.openingPause && s.speaking)
}
