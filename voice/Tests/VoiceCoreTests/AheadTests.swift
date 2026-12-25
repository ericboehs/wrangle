import Foundation
import Testing
@testable import VoiceCore

private func chunk(_ level: Float) -> [Float] { [Float](repeating: level, count: Sentences.chunk) }

/// What the detector's probabilities come to: s started, p paused, r resumed, E ended, - nothing. `levels`: how loud each
/// chunk is, else as loud as it is likely speech.
private func events(_ probabilities: [Float], levels: [Float]? = nil) -> String {
    var sentences = Sentences()
    return probabilities.enumerated().map { index, probability in
        let found = sentences.feed(chunk(levels?[index] ?? (probability < Sentences.quietBelow ? 0.001 : 0.1)), probability: probability, at: .now).map { event in
            switch event {
            case .started: "s"
            case .paused: "p"
            case .resumed: "r"
            case .ended: "E"
            }
        }
        return found.isEmpty ? "-" : found.joined()
    }.joined()
}

@Test func theQuietBeforeTheEndIsAsLongAsEver() {
    #expect(Sentences.quietChunks == 3)
    #expect(events([0.9, 0.1, 0.1, 0.1]) == "sp-E")
    #expect(events([0.9, 0.9, 0.1, 0.1]) == "s-p-")
}

@Test func speechAfterAPauseVoidsIt() {
    #expect(events([0.9, 0.1, 0.9, 0.1, 0.1, 0.1]) == "sprp-E")
    #expect(events([0.9, 0.1, 0.1, 0.9, 0.1, 0.1, 0.1]) == "sp-rp-E")
    // Not quite speech, nor quiet: it counts as before for the end, and voids what was heard before it.
    #expect(events([0.9, 0.1, 0.4, 0.1, 0.1]) == "sprpE")
    #expect(events([0.9, 0.1, 0.1, 0.4, 0.1]) == "sp-rE")
    #expect(events([0.4, 0.1, 0.1]) == "---")
}

@Test func aFaintWordAfterAPauseVoidsItThoughTheDetectorMissesIt() {
    // It ends when it always did, but the words before the pause are not taken for all of it.
    #expect(events([0.9, 0.1, 0.1, 0.1], levels: [0.1, 0.05, 0.001, 0.02]) == "sp-rE")
    #expect(events([0.9, 0.1, 0.1, 0.1], levels: [0.1, 0.05, 0.02, 0.001]) == "sprpE")
    #expect(events([0, 0.9, 0.1, 0.1, 0.1], levels: [0.001, 0.5, 0.05, 0.001, 0.04]) == "-sp-rE")
    // The noise of a room is no word.
    #expect(events([0, 0.9, 0.1, 0.1, 0.1], levels: [0.004, 0.1, 0.05, 0.005, 0.005]) == "-sp-E")
}

@Test func aSentenceCutInSpeechHasNoPauseAtItsEnd() {
    let most = Sentences.longest / Sentences.chunk
    let cut = events([Float](repeating: 0.9, count: most - 1) + [0.1, 0.9])
    #expect(cut.hasSuffix("prE"))
}

@Test func aPauseHoldsWhatWasSaidUpToIt() {
    var sentences = Sentences()
    var said = [Int]()
    for probability: Float in [0.05, 0.05, 0.9, 0.9, 0.05, 0.05, 0.05] {
        for event in sentences.feed(chunk(probability / 10), probability: probability, at: .now) {
            switch event {
            case let .paused(samples), let .ended(samples, _, _, _): said.append(samples.count / Sentences.chunk)
            default: break
            }
        }
    }
    #expect(said == [5, 7])
    // Dropped half heard: the next one begins afresh.
    _ = sentences.feed(chunk(0.1), probability: 0.9, at: .now)
    _ = sentences.feed(chunk(0), probability: 0.1, at: .now)
    sentences.reset()
    #expect(sentences.feed(chunk(0.1), probability: 0.9, at: .now) == [.started])
    #expect(sentences.feed(chunk(0.1), probability: 0.9, at: .now) == [])
}

private func listening() -> Session {
    var session = Session()
    _ = session.toggle()
    return session
}

@Test func onlyARequestIsPlannedAheadAndNothingComesOfIt() {
    let session = listening()
    #expect(session.request(in: "Click Rose.") == "Click Rose")
    #expect(session.request(in: "click Rose") == "click Rose")
    #expect(session == listening() || session.phase == .listening)
    for text in ["", "Stop.", "stop listening", "wait", "Rose", "yes"] { #expect(session.request(in: text) == nil, "\(text)") }
    // The user's agents are asked, not planned.
    #expect(session.request(in: "which agents are running") == nil)
    #expect(Session().request(in: "click Rose") == nil)
}

@Test func nothingIsPlannedWhileSomethingRunsOrIsAskedOrACallIsOn() throws {
    var working = listening()
    _ = working.heard(Heard("open safari", started: .now, ended: .now))
    #expect(working.request(in: "click Rose") == nil)
    let plan = try Plan(request: "click send", batch: #"[{"action":"click","says":"Send"}]"#, app: "Mail")
    _ = working.ask(.plan(plan))
    #expect(working.question != nil)
    #expect(working.request(in: "click Rose") == nil)
    #expect(working.request(in: "yes") == nil)
    var call = listening()
    _ = call.microphone(busy: true)
    #expect(call.request(in: "click Rose") == nil)
    var asked = listening()
    asked.finished(reply: "Which one?")
    #expect(asked.request(in: "the red one") == nil)
}

@MainActor private func rose(_ app: String = "Garden", _ request: String = "click Rose", process: Int32 = 1) -> PlanKey {
    PlanKey(request: request, app: app, bundle: "test.garden", process: process)
}

@MainActor @Test func whatWasWorkedOutIsHandedOutOnceForTheSameWordsInTheSameApp() async {
    let ahead = Ahead<PlanKey, Int>()
    var runs = 0
    ahead.begin(rose()) { runs += 1; return 1 }
    do { let r = await ahead.take(rose()); #expect(r == 1) }
    do { let r = await ahead.take(rose()); #expect(r == nil) }
    for other in [rose("Mail"), rose("Garden", "click Rose and close it"), rose(process: 2)] {
        ahead.begin(rose()) { runs += 1; return 1 }
        do { let r = await ahead.take(other); #expect(r == nil) }
        // Not kept for later either.
        do { let r = await ahead.take(rose()); #expect(r == nil) }
    }
    do { let r = await Ahead<PlanKey, Int>().take(rose()); #expect(r == nil) }
}

@MainActor @Test func whatIsDroppedIsCancelledAndNeverHandedOut() async {
    let ahead = Ahead<Int, Int>()
    var began = false, cancelled = false
    ahead.begin(1) { began = true; return 1 }
    ahead.drop()
    do { let r = await ahead.take(1); #expect(r == nil) }
    #expect(!began)
    // While it runs, and while it is waited for.
    ahead.begin(2) {
        try? await Task.sleep(for: .seconds(5))
        cancelled = Task.isCancelled
        return 2
    }
    async let waited = ahead.take(2)
    try? await Task.sleep(for: .milliseconds(50))
    ahead.drop()
    do { let r = await waited; #expect(r == nil) }
    #expect(cancelled)
    // A newer one takes its place.
    ahead.begin(3) { 3 }
    ahead.begin(4) { 4 }
    do { let r = await ahead.take(4); #expect(r == 4) }
}

@MainActor @Test func aStoppedRequestStopsWhatItWaitsFor() async {
    let ahead = Ahead<Int, Int>()
    ahead.begin(1) { try? await Task.sleep(for: .seconds(5)); return 1 }
    let began = ContinuousClock.now
    let request = Task { await ahead.take(1) }
    try? await Task.sleep(for: .milliseconds(50))
    request.cancel()
    do { let r = await request.value; #expect(r == nil) }
    #expect(ContinuousClock.now - began < .seconds(3))
}
