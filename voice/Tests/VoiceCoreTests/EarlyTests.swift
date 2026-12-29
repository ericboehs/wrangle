import Testing
@testable import VoiceCore

@Test func completeOpening() {
    var opening = Opening()
    #expect(opening.observe("Okay, please open Atlas") == nil)
    #expect(opening.observe("Okay, please open Atlas and") == nil)
    #expect(opening.observe("Okay, please open Atlas and scroll") == "atlas")
    #expect(opening.observe("open Atlas and scroll down") == nil)
    for phrase in ["in Atlas, scroll down", "scroll down in Atlas then", "can you bring up Atlas Blue and"] {
        var trial = Opening()
        #expect(trial.observe(phrase) == nil)
        #expect(trial.observe(phrase) == (phrase.contains("Blue") ? "atlas blue" : "atlas"))
    }
}

@Test func neverOpen() {
    for phrase in ["don't open Atlas and", "open Atlas app", "open Atlas and type", "open Atlas and ask",
                   "open Atlas and scroll?", "open Atlas and later", "open Atlas and stop", "open Atlas if",
                   "open Atlas/file and", "open ‘Atlas’ and", "open Atlas then search", "open Atlas on my phone",
                   "say open Atlas and", "open Atlas instead of", "open Atlas and then write", "open Atlas and not"] {
        var trial = Opening()
        #expect(trial.observe(phrase) == nil)
        #expect(trial.observe(phrase) == nil, "\(phrase)")
    }
}

@Test func shortPauseKeepsTheNextWords() {
    var cut = Sentences()
    let at = ContinuousClock.now
    let voice = [Float](repeating: 1, count: Sentences.chunk)
    let quiet = [Float](repeating: 0, count: Sentences.chunk)
    _ = cut.feed(voice, probability: 1, at: at)
    #expect(cut.finishPause(at: at) == nil)
    _ = cut.feed(quiet, probability: 0, at: at + .milliseconds(256))
    let end = at + .milliseconds(512)
    #expect(cut.finishPause(at: end) == .ended(samples: voice + quiet, started: at, speech: at, ended: end))
    #expect(cut.feed(voice, probability: 1, at: end) == [.started])
    #expect(cut.sofar == quiet + voice)
    #expect(Continuation.after("Scroll down.", "In Atlas") == "Scroll down In Atlas")
    #expect(Continuation.after("Open Atlas", "And write hello") == "write hello")
    #expect(Continuation.after("Open Atlas", "And yes") == "And yes")
}

@Test func earlySwitchAndBlockedTargets() throws {
    let args = ["--key", "ctrl+option+space", "--no-early-open"]
    #expect(try !Launch(args, test: false).earlyOpen)
    let rules = EarlyDestinations(sites: [:], blocked: ["atlas", "org.blocked"], families: ["org.unsafe."], browsers: [])
    #expect(!rules.allows("Atlas", bundle: "org.other"))
    #expect(!rules.allows("Other", bundle: "org.Blocked"))
    #expect(!rules.allows("Other", bundle: "org.unsafe.tool"))
    #expect(rules.allows("Other", bundle: "org.other"))
}

@Test func onlyShortCompletePlans() throws {
    func quick(_ words: String, _ step: String) throws -> Bool {
        try Plan(request: words, batch: "[\(step)]", app: "Atlas", bundle: "").shortPause
    }
    let wheel = #"{"action":"wheel","to":"down"}"#
    #expect(try !quick("Scroll down.", wheel))
    #expect(try quick("Scroll down one page.", #"{"action":"wheel","to":"down","by":1}"#))
    #expect(try !quick("Open Notes", #"{"action":"open","app":"Notes"}"#))
    #expect(try quick("Open Atlas", #"{"action":"open","app":"Atlas"}"#))
    #expect(try quick("Next tab", #"{"action":"key","key":"ctrl+Tab"}"#))
    for text in ["scroll down,", "scroll down and", "scroll down then", "scroll down actually", "scroll down?"] {
        #expect(try !quick(text, wheel))
    }
    #expect(try !quick("click settings", #"{"action":"click","says":"settings"}"#))
    #expect(try !quick("press command v", #"{"action":"key","key":"super+v"}"#))
}
