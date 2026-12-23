import Foundation
import Testing
import VoiceCore

private let t0 = ContinuousClock.now
private func at(_ seconds: Double) -> ContinuousClock.Instant { t0 + .seconds(seconds) }
private func said(_ text: String, from: Double, to: Double? = nil) -> Heard {
    Heard(text, started: at(from), ended: at(to ?? from + 0.6))
}
private func started(echoFree: Bool = true) -> Session {
    var session = Session(echoFree: echoFree)
    _ = session.toggle(now: t0)
    return session
}
private func risky() throws -> Plan {
    try Plan(request: "click send", batch: #"[{"action":"click","says":"Send"}]"#, app: "Mail")
}

@Test func theHotKeyStartsAndEndsTheSession() {
    var session = Session()
    do { let r = session.toggle(now: t0); #expect(r == .start) }
    #expect(session.phase == .listening)
    _ = session.heard(said("open safari please", from: 1))
    #expect(session.phase == .working(.local))
    // From anywhere, everything stops.
    do { let r = session.toggle(); #expect(r == .end) }
    #expect(session.phase == .idle)
    do { let r = session.heard(said("open safari", from: 2)); #expect(r.isEmpty) }
}

@Test func eachSentenceIsActedOnAndStrayWordsAreDropped() {
    var session = started()
    do { let r = session.heard(said("Safari.", from: 1)); #expect(r.isEmpty) }
    do { let r = session.heard(said("  ", from: 1)); #expect(r.isEmpty) }
    do { let r = session.heard(said("stop", from: 1)); #expect(r.isEmpty) }
    do { let r = session.heard(said("Open Safari.", from: 1)); #expect(r == [.act("Open Safari", answering: false)]) }
    session.finished(now: at(2))
    do { let r = session.heard(said("hide slack", from: 3)); #expect(r == [.act("hide slack", answering: false)]) }
    // While a local command runs, other talk is dropped; "stop" stops it.
    do { let r = session.heard(said("new tab", from: 3.5)); #expect(r.isEmpty) }
    do { let r = session.heard(said("Stop!", from: 4)); #expect(r == [.stopAction]) }
}

@Test func aQuestionInTheAgentsReplyLetsOneWordThrough() {
    var session = started()
    _ = session.heard(said("find the file", from: 1))
    do { let r = session.delegate(); #expect(r) }
    session.finished(reply: "Which one, the PDF or the doc?")
    do { let r = session.heard(said("PDF", from: 3)); #expect(r == [.act("PDF", answering: true)]) }
    _ = session.delegate()
    session.finished(reply: "Done.")
    do { let r = session.heard(said("thanks", from: 5)); #expect(r.isEmpty) }
}

@Test func stopListeningEndsTheSessionFromAnywhere() throws {
    var session = started()
    _ = session.heard(said("find the file", from: 1))
    _ = session.delegate()
    _ = session.ask(.agent(1), now: at(2))
    do { let r = session.heard(said("Stop listening.", from: 5)); #expect(r == [.end]) }
    #expect(!session.active)
}

@Test func speakingHoldsTheAgentAndTheSentenceCorrectsIt() {
    var session = started()
    _ = session.heard(said("find the file", from: 1))
    _ = session.delegate()
    do { let r = session.speechStarted(now: at(2)); #expect(r == .hold) }
    #expect(session.phase == .held(byUser: false))
    do { let r = session.heard(said("No, the other one.", from: 2)); #expect(r == [.say("No, the other one")]) }
    #expect(session.phase == .working(.agent))
    // Nothing heard after all: it goes on.
    _ = session.speechStarted(now: at(3))
    do { let r = session.heard(said("", from: 3)); #expect(r == [.resume]) }
    // "Stop" stops only the action; the session stays.
    do { let r = session.heard(said("stop", from: 4)); #expect(r == [.stopAction]) }
    #expect(session.active)
    // Speech while nothing runs holds nothing.
    session.finished()
    do { let r = session.speechStarted(); #expect(r == nil) }
}

@Test func usingTheMacHoldsTheAgentUntilTheUserSpeaks() {
    var session = started()
    do { let r = session.userInput(); #expect(r == nil) }
    _ = session.heard(said("find the file", from: 1))
    do { let r = session.userInput(); #expect(r == nil) }
    _ = session.delegate()
    do { let r = session.userInput(); #expect(r == .hold) }
    do { let r = session.userInput(); #expect(r == nil) }
    do { let r = session.heard(said("", from: 3)); #expect(r == [.resume]) }
}

@Test func onlyALateShortExactYesApproves() throws {
    let yes: [(Heard, Bool)] = [
        (said("Yes.", from: 1.21), true),
        (said("yes, do it!", from: 5), true),
        (said("YES", from: 29.9), true),
        // Begun too soon after the question appeared, or before it.
        (said("yes", from: 1.19), false),
        (said("yes", from: 0.5), false),
        (said("yes", from: -0.2), false),
        // Not exact, or too long to be a plain yes.
        (said("yes please", from: 2), false),
        (said("yeah", from: 2), false),
        (said("yes send it", from: 2), false),
        (said("yes", from: 2, to: 6), false),
    ]
    for (sentence, approves) in yes {
        var session = started()
        _ = session.heard(said("click send", from: 0, to: -0.5))
        do { let r = session.ask(.plan(try risky()), now: at(0)); #expect(r) }
        let effects = session.heard(sentence)
        if sentence.started < at(0) {
            #expect(effects.isEmpty, "\(sentence.text) from before the question is not about it")
            #expect(session.question != nil)
        } else {
            #expect(effects == [.answer(.plan(try risky()), yes: approves)], "\(sentence.text)")
            #expect(session.phase == (approves ? .working(.local) : .listening))
        }
    }
}

@Test func withoutVoiceProcessingAYesIsNeverAccepted() throws {
    var session = started(echoFree: false)
    _ = session.heard(said("click send", from: 0))
    _ = session.ask(.plan(try risky()), now: at(1))
    do { let r = session.heard(said("yes", from: 5)); #expect(r == [.answer(.plan(try risky()), yes: false)]) }
}

@Test func oneYesAnswersOneQuestion() {
    var session = started()
    _ = session.heard(said("find the file", from: 0))
    _ = session.delegate()
    _ = session.ask(.agent(1), now: at(1))
    do { let r = session.heard(said("yes", from: 3)); #expect(r == [.answer(.agent(1), yes: true)]) }
    // The next question needs its own yes; the same sentence, or one begun before it, never answers it.
    _ = session.ask(.agent(2), now: at(4))
    do { let r = session.heard(said("yes", from: 3)); #expect(r.isEmpty) }
    #expect(session.question == .agent(2))
    do { let r = session.heard(said("No", from: 6)); #expect(r == [.answer(.agent(2), yes: false)]) }
    // Anything else on the agent's question is a no and a correction.
    _ = session.ask(.agent(3), now: at(7))
    do { let r = session.heard(said("the blue one", from: 9)); #expect(r == [.answer(.agent(3), yes: false), .say("the blue one")]) }
    _ = session.ask(.agent(4), now: at(10))
    do { let r = session.heard(said("stop", from: 12)); #expect(r == [.answer(.agent(4), yes: false), .stopAction]) }
}

@Test func silenceIsANoAndEscIsANo() throws {
    var session = started()
    _ = session.heard(said("click send", from: 0))
    _ = session.ask(.offer("click send", app: "Mail"), now: at(1))
    do { let r = session.tick(now: at(30)); #expect(r == nil) }
    do { let r = session.tick(now: at(31)); #expect(r == .answer(.offer("click send", app: "Mail"), yes: false)) }
    #expect(session.phase == .listening)
    _ = session.heard(said("click send", from: 32))
    _ = session.ask(.plan(try risky()), now: at(33))
    #expect(session.holdsEscape)
    do { let r = session.escape(); #expect(r == .answer(.plan(try risky()), yes: false)) }
    #expect(!session.holdsEscape)
    do { let r = session.escape(); #expect(r == nil) }
    // Questions go up only while something runs.
    do { let r = session.ask(.plan(try risky())); #expect(!r) }
}

@Test func escStopsWhatRunsAndIsTakenOnlyThen() {
    var session = started()
    #expect(!session.holdsEscape)
    _ = session.heard(said("find the file", from: 0))
    #expect(session.holdsEscape)
    _ = session.delegate()
    do { let r = session.escape(); #expect(r == .stopAction) }
    #expect(session.active)
}

@Test func twoQuietMinutesEndTheSessionButNotWhileItWorks() {
    var session = started()
    do { let r = session.tick(now: at(119)); #expect(r == nil) }
    _ = session.heard(said("find the file", from: 100), now: at(100))
    _ = session.delegate()
    do { let r = session.tick(now: at(500)); #expect(r == nil) }
    session.finished(now: at(500))
    do { let r = session.tick(now: at(619)); #expect(r == nil) }
    do { let r = session.tick(now: at(620)); #expect(r == .end) }
    #expect(!session.active)
}

@Test func anotherAppOnTheMicrophonePausesTheSession() {
    var session = started()
    _ = session.heard(said("find the file", from: 1))
    _ = session.delegate()
    do { let r = session.microphone(busy: true); #expect(r == .hold) }
    do { let r = session.heard(said("open safari now", from: 2)); #expect(r.isEmpty) }
    do { let r = session.speechStarted(); #expect(r == nil) }
    do { let r = session.microphone(busy: false); #expect(r == .resume) }
    #expect(session.phase == .working(.agent))
}

@Test func sentencesEndAfterQuietWithTheHalfSecondBefore() {
    var sentences = Sentences()
    let chunk = [Float](repeating: 0.1, count: Sentences.chunk)
    let step = Double(Sentences.chunk) / Double(Sentences.rate)
    var events = [Sentences.Event]()
    var index = 0
    func feed(_ probability: Float) {
        events += sentences.feed(chunk, probability: probability, at: at(Double(index) * step))
        index += 1
    }
    for _ in 0..<5 { feed(0) }
    #expect(events.isEmpty)
    feed(0.9)
    #expect(events == [.started])
    for _ in 0..<4 { feed(0.9) }
    // A short pause does not end it.
    feed(0.1); feed(0.1); feed(0.9)
    #expect(events.count == 1)
    feed(0.1); feed(0.1); feed(0.1)
    #expect(events.count == 2)
    guard case let .ended(samples, begun, ended) = events[1] else { Issue.record("no end"); return }
    // Two chunks before the speech are kept, and the sentence starts with them.
    #expect(begun == at(3 * step))
    #expect(samples.count == (2 + 1 + 4 + 3 + 3) * Sentences.chunk)
    #expect(abs((ended - at(Double(index) * step)) / .milliseconds(1)) < 1)
    // Cut at a minute.
    var long = Sentences()
    var cut = [Sentences.Event]()
    for n in 0..<(Sentences.longest / Sentences.chunk + 2) {
        cut += long.feed(chunk, probability: 0.9, at: at(Double(n) * step))
    }
    #expect(cut.count == 3)  // started, cut, and the rest begins the next sentence
    if case let .ended(samples, _, _) = cut[1] { #expect(samples.count <= Sentences.longest) }
}

@Test func audioFeedsAreFilesOfTheUsersOwnAndWaits() throws {
    #expect(try Feed.parse("/a.wav,question,/b.wav,idle,working,pause:1.5")
        == [.file("/a.wav"), .question, .file("/b.wav"), .idle, .working, .pause(1.5)])
    #expect(throws: (any Error).self) { try Feed.parse("a.wav") }
    #expect(throws: (any Error).self) { try Feed.parse("pause:x") }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("a.wav")
    try Data([0]).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    #expect(Feed.trusted(file.path))
    #expect(!Feed.trusted(file.path, uid: getuid() + 1))
    try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: file.path)
    #expect(!Feed.trusted(file.path))
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: dir.path)
    #expect(!Feed.trusted(file.path))
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    let link = dir.appendingPathComponent("link.wav")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    #expect(!Feed.trusted(link.path))
    #expect(!Feed.trusted(dir.appendingPathComponent("missing.wav").path))
}

