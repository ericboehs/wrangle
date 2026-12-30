import Testing
@testable import VoiceCore

@Test func onlyPlainSpokenClicksCanLookAhead() throws {
    func eligible(_ words: String, _ steps: String, said: String? = nil) throws -> Bool {
        try Plan(request: words, batch: steps, app: "Atlas", bundle: "org.example.atlas", said: said).canLookAhead
    }
    let click = #"[{"action":"click","says":"Blue River"}]"#
    #expect(try eligible("Click Blue River", click))
    #expect(try !eligible("Click Blue River", click, said: "play a routine"))
    #expect(try !eligible("Click Blue River", #"[{"action":"click","says":"Blue River","number":2}]"#))
    #expect(try !eligible("Click Blue River", #"[{"action":"click","says":"Blue River"},{"action":"click","says":"Oak"}]"#))
    #expect(try !eligible("Click Send", #"[{"action":"click","says":"Send"}]"#))
    #expect(try !eligible("Click Blue, no, River", click))
    #expect(try !eligible("Click Blue", click))
}

@Test func idleAgentDoesNotBlockEarlyActions() {
    var session = Session()
    func blocked(request: Bool = false, thinking: Bool = false) -> Bool {
        session.earlyDecline(request: request, thinking: thinking, muted: false, checked: true, dry: false) != nil
    }
    _ = session.toggle()
    _ = session.speechStarted()
    _ = session.heard(Heard("describe this page", started: .now, ended: .now))
    let delegated = session.delegate()
    #expect(delegated)
    _ = session.agentStarted()
    #expect(blocked())
    let working = session
    _ = session.userInput()
    #expect(blocked())
    session = working
    let asked = session.ask(.agent(1))
    #expect(asked)
    #expect(blocked())
    session.finished(reply: "Which page?")
    #expect(blocked())
    session.finished(reply: "Done.")
    #expect(!blocked())
    #expect(blocked(request: true))
    #expect(blocked(thinking: true))
    #expect(!Opening.agrees("open Book and write what you found", with: "atlas"))
    #expect(Opening.agrees("open Atlas and write what you found", with: "atlas"))
}

@Test func readinessAfterExactName() {
    for word in ["when", "once"] {
        for state in ["there", "open", "ready"] {
            var opening = Opening(names: ["Atlas"])
            let prefix = "I want you to open Atlas and then, \(word) it is"
            #expect(opening.observe(prefix) == nil)
            let full = prefix + " \(state), scroll down a bit"
            #expect(Opening.agrees(full, with: "atlas"))
            let first = opening.observe(full)
            #expect(first == "atlas" || opening.observe(full) == "atlas")
        }
    }
    for tail in ["when I say so", "and then when I say so", "and then when it is ready tomorrow", "and then when it is open if possible"] {
        var opening = Opening(names: ["Atlas"])
        for _ in 0..<2 { #expect(opening.observe("Open Atlas " + tail) == nil) }
    }
}

@Test func completeOpening() {
    var opening = Opening(names: ["Atlas"])
    #expect(opening.observe("Okay, please open Atlas") == nil)
    #expect(opening.observe("Okay, please open Atlas and") == nil)
    #expect(opening.observe("Okay, please open Atlas and scroll") == "atlas")
    #expect(opening.observe("open Atlas and scroll down") == nil)
    for phrase in ["in Atlas, scroll down", "scroll down in Atlas then", "can you bring up Atlas Blue and"] {
        var trial = Opening(names: ["Atlas", "Atlas Blue"])
        #expect(trial.observe(phrase) == nil)
        #expect(trial.observe(phrase) == (phrase.contains("Blue") ? "atlas blue" : "atlas"))
    }
}

@Test func installedNamesCloseOnlyWhenUnambiguous() {
    for tail in ["and write hello", "and search for something", "then ask what time it is", "and tell someone", "so I can work"] {
        var trial = Opening(names: ["Atlas", "Atlas Pro", "Atlas On Call"])
        let phrase = "Open Atlas " + tail
        #expect(trial.observe(phrase) == nil)
        #expect(trial.observe(phrase) == "atlas", "\(phrase)")
    }
    var partial = Opening(names: ["Atlas", "Atlas Pro"])
    #expect(partial.observe("Open Atlas Pro set.") == nil)
    #expect(partial.observe("Open Atlas Pro setting.") == nil)
    #expect(partial.observe("Open Atlas Pro settings.") == nil)
    for phrase in ["Open Atlas Pro", "Open Atlas P", "Open Atlas on", "Open Atlas on the left", "Open Atlas app", "Open Atlas store", "Open Atlas, no, Mail", "He told me to open Atlas and", "Open Atlas tomorrow", "Open Atlas when ready", "Open Atlas and don't write"] {
        var trial = Opening(names: ["Atlas", "Atlas Pro", "Atlas On Call"])
        #expect(trial.observe(phrase) == nil)
        #expect(trial.observe(phrase) == nil, "\(phrase)")
    }
}

@Test func neverOpen() {
    for phrase in ["don't open Atlas and", "open Atlas app", "open Atlas and wait", "open Atlas and actually",
                   "open Atlas and scroll?", "open Atlas and later", "open Atlas and stop", "open Atlas if",
                   "open Atlas/file and", "open ‘Atlas’ and", "open Atlas then don't", "open Atlas on my phone",
                   "say open Atlas and", "open Atlas instead of", "open Atlas and then tomorrow", "open Atlas and not"] {
        var trial = Opening(names: ["Atlas"])
        #expect(trial.observe(phrase) == nil)
        #expect(trial.observe(phrase) == nil, "\(phrase)")
    }
}

@Test func aPlanThatTakesLongerStillShortensTheSamePause() {
    let start = ContinuousClock.now
    let voice = [Float](repeating: 1, count: Sentences.chunk), quiet = [Float](repeating: 0, count: Sentences.chunk)
    func at(_ chunk: Int) -> ContinuousClock.Instant { start + .milliseconds(256 * chunk) }
    var cut = Sentences()
    _ = cut.feed(voice, probability: 1, at: at(0))
    _ = cut.feed(quiet, probability: 0, at: at(1))
    #expect(cut.feed(quiet, probability: 0, at: at(2)) == [])
    #expect(cut.finishPause() == .ended(samples: voice + quiet + quiet, started: at(0), speech: at(0), ended: at(3)))
    #expect(cut.finishPause() == nil)
    #expect(cut.feed(voice, probability: 1, at: at(3)) == [.started])
    #expect(cut.sofar == quiet + quiet + voice)

    // More words or an unsure chunk in the pause: the words heard before it may not be all.
    for (samples, probability) in [(voice, Float(1)), (quiet, 0.4)] {
        var more = Sentences()
        _ = more.feed(voice, probability: 1, at: at(0))
        _ = more.feed(quiet, probability: 0, at: at(1))
        #expect(more.feed(samples, probability: probability, at: at(2)) == [.resumed])
        #expect(more.finishPause() == nil)
    }
    // A faint sound begins another pause, to be heard again with that sound in it.
    let faint = [Float](repeating: 0.2, count: Sentences.chunk)
    var again = Sentences()
    _ = again.feed(voice, probability: 1, at: at(0))
    _ = again.feed(quiet, probability: 0, at: at(1))
    #expect(again.feed(faint, probability: 0, at: at(2)) == [.resumed, .paused(samples: voice + quiet + faint)])
}

@Test func shortPauseKeepsTheNextWords() {
    var cut = Sentences()
    let at = ContinuousClock.now
    let voice = [Float](repeating: 1, count: Sentences.chunk)
    let quiet = [Float](repeating: 0, count: Sentences.chunk)
    _ = cut.feed(voice, probability: 1, at: at)
    #expect(cut.finishPause() == nil)
    _ = cut.feed(quiet, probability: 0, at: at + .milliseconds(256))
    let end = at + .milliseconds(512)
    #expect(cut.finishPause() == .ended(samples: voice + quiet, started: at, speech: at, ended: end))
    #expect(cut.feed(voice, probability: 1, at: end) == [.started])
    #expect(cut.sofar == quiet + voice)
    #expect(Continuation.after("Scroll down.", "In Atlas") == "Scroll down In Atlas")
    #expect(Continuation.after("Open Atlas.", "And write hello") == "Open Atlas And write hello")
    let polite = Continuation.after("Can you open Atlas?", "And write hello")
    #expect(polite == "Can you open Atlas And write hello")
    #expect(Continuation.remainder(polite, after: "Can you open Atlas?") == "write hello")
    #expect(Continuation.after("Scroll up.", "One page.") == "scroll up one page")
    #expect(Continuation.after("Scroll down", "a bit") == "scroll down a little")
    #expect(Continuation.after("Scroll down", "a little more") == "scroll down a little")
    #expect(Continuation.after("Scroll down", "to the bottom") == "scroll to the bottom")
    #expect(Continuation.after("Open Atlas.", "No, Mail.") == "Open Atlas No, Mail.")
    #expect(Continuation.after("Open Atlas", "And yes") == "And yes")
    for prefix in ["Please open Atlas", "Go to Atlas", "Bring up Atlas", "Switch to Atlas", "Launch Atlas"] {
        let sentence = Continuation.after(prefix, "and then scroll down.")
        #expect(Continuation.remainder(sentence, after: prefix) == "scroll down.")
    }
    let full = Continuation.after("Open Notes.", "and write hello")
    #expect(Continuation.remainder(full, after: "Open Notes.") == "write hello")
    #expect(Continuation.after("Open Atlas.", "on the left") == "Open Atlas on the left")
    #expect(Continuation.remainder("Open Atlas on the left", after: "Open Atlas.") == "on the left")
    for control in ["stop", "cancel", "wait", "never mind", "leave it", "delete it", "send it"] {
        #expect(Continuation.after("Open Atlas.", "No, \(control).") == "No, \(control).")
    }
}

@Test func openingBoundaries() throws {
    let sites = ["Google", "Apple", "Amazon", "YouTube"]
    for name in ["Google Calendar", "Google Docs", "Apple Music", "Amazon Prime", "YouTube Music", "Notes app", "Mail merge"] {
        var trial = Opening(names: ["Notes", "Mail"], sites: sites)
        for _ in 0..<2 { #expect(trial.observe("Open \(name) and scroll") == nil) }
    }
    var trial = Opening(names: [], sites: sites)
    #expect(trial.observe("Can you open Google and?") == nil)
    #expect(trial.observe("Can you open Google and scroll?") == "google")
    let corrected = try Plan(request: "Open Atlas, no, Book", batch: #"[{"action":"open","app":"Book"}]"#, app: "Finder")
    #expect(corrected.clickInstead == nil)
}

@Test func joinedOriginsStaySeparateFromSpokenWords() {
    let browser = ReplayEnd(app: "Browser", bundle: "org.browser", site: "example.org")
    let target = ReplayEnd(app: "Book", bundle: "org.book", site: "")
    let text = "Open Book on the left"
    for origins in [[browser], [browser, target]] {
        var route = AgentRoute(origins)
        route.opened = true
        let line = AgentReply.request(1, text, app: target.app, route: route).line
        #expect(line.contains(#""opened":true"#))
        #expect(line.contains(#""site":"example.org""#))
        #expect(line.contains(#""text":"Open Book on the left""#))
        #expect(!line.contains("already done"))
    }
}

@Test func aClickInsteadOfAnOpeningKeepsWhereItWasSaid() throws {
    var opening = try Plan(request: "go to drafts", batch: #"[{"action":"open","app":"drafts"}]"#, app: "Book", bundle: "org.book",
                           said: "Open Book and go to drafts")
    opening.route = AgentRoute([ReplayEnd(app: "Browser", bundle: "org.browser", site: "example.org")])
    opening.route.opened = true
    let request = try #require(opening.clickInstead)
    let click = try opening.clicking(request, batch: #"[{"action":"click","says":"drafts"}]"#)
    #expect(click.route == opening.route)
    #expect(click.screenFallback && !click.spokenClick)
    #expect(!click.arguments(allowing: []).contains("--by-sound"))
    #expect(click.said == "Open Book and go to drafts")
    #expect(click.app == "Book" && click.bundle == "org.book" && click.request == request)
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

@Test func shortScrollNeedsTheSameWholeCommandAndOneMatchingStep() throws {
    func short(_ heard: String, _ request: String, _ batch: String) throws -> Bool {
        try Plan(request: request, batch: batch, app: "Atlas", bundle: "org.atlas").shortScroll(heard)
    }
    let down = #"[{"action":"wheel","to":"down"}]"#
    #expect(try short("Scroll down.", "Scroll down", down))
    #expect(try short("Scroll up", "scroll up", #"[{"action":"wheel","to":"up"}]"#))
    #expect(try short("Scroll down a bit.", "scroll down a bit", #"[{"action":"wheel","to":"down","by":0.2}]"#))
    #expect(try short("Scroll to the bottom.", "scroll to the bottom", #"[{"action":"wheel","to":"bottom"}]"#))
    for heard in ["Don't scroll down", "Scroll down, no, up", "Scroll down and click Rose", "Scroll down?", "Scroll down in Atlas"] {
        #expect(try !short(heard, "scroll down", down))
    }
    #expect(try !short("Scroll up", "scroll up", down))
    #expect(try !short("Scroll down a bit", "scroll down a bit", down))
    #expect(try !short("Scroll down", "scroll down", #"[{"action":"wheel","to":"down"},{"action":"click","says":"Rose"}]"#))
}

@Test func onlyShortCompletePlans() throws {
    func quick(_ words: String, _ step: String) throws -> Bool {
        try Plan(request: words, batch: "[\(step)]", app: "Atlas", bundle: "").shortPause
    }
    let wheel = #"{"action":"wheel","to":"down"}"#
    #expect(try !quick("Scroll down.", wheel))
    #expect(try !quick("Scroll down one page.", #"{"action":"wheel","to":"down","by":1}"#))
    let site = #"{"action":"open","url":"https://atlas.example"}"#
    for text in ["Okay, go to atlas.example.", "Now, open Atlas!", "Hey, open Atlas?", "Can you open Atlas?"] {
        #expect(try quick(text, site))
    }
    for text in ["Open Atlas, please", "Open Atlas...", "Open Atlas…", "Open Atlas and Book", "Open Atlas no Book",
                 "Open Atlas. Open Book.", "Okay, open Delete!", "Open Atlas, no, Book", "Open Atlas then Book"] {
        #expect(try !quick(text, site))
    }
    #expect(try quick("Open display settings", #"{"action":"settings","to":"displays"}"#))
    #expect(try !quick("Search for blue", #"{"action":"open","url":"https://atlas.example/search?q=blue"}"#))
    #expect(try !quick("Go to Atlas", #"{"action":"open","url":"file:///Atlas"}"#))
    #expect(try quick("Open Notes", #"{"action":"open","app":"Notes"}"#))
    #expect(try quick("Open Atlas", #"{"action":"open","app":"Atlas"}"#))
    #expect(try !quick("Next tab", #"{"action":"key","key":"ctrl+Tab"}"#))
    for text in ["scroll down,", "scroll down and", "scroll down then", "scroll down actually", "scroll down?"] {
        #expect(try !quick(text, wheel))
    }
    #expect(try !quick("click settings", #"{"action":"click","says":"settings"}"#))
    #expect(try !quick("press command v", #"{"action":"key","key":"super+v"}"#))
}
