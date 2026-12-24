import Foundation
import Testing
@testable import VoiceCore
@testable import wrangle_voice

private let t0 = ContinuousClock.now
private func at(_ seconds: Double) -> ContinuousClock.Instant { t0 + .seconds(seconds) }
private func said(_ text: String, from: Double, to: Double? = nil) -> Heard {
    Heard(text, started: at(from), ended: at(to ?? from + 0.6))
}
/// Speech heard by the detector at `speech`, with the usual half second before it.
private func spoken(_ text: String, at speech: Double) -> Heard {
    Heard(text, started: at(speech - 0.51), speech: at(speech), ended: at(speech + 1.3))
}
private func working(_ request: String = "find the file") -> Session {
    var session = started()
    _ = session.heard(said(request, from: 0))
    _ = session.delegate()
    _ = session.agentStarted()
    return session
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
    // Nothing should run, but if an agent does after all, "stop" reaches it.
    do { let r = session.heard(said("stop", from: 1)); #expect(r == [.stopAction]) }
    #expect(session.phase == .listening)
    do { let r = session.heard(said("Open Safari.", from: 1)); #expect(r == [.act("Open Safari", answering: false)]) }
    session.finished(now: at(2))
    do { let r = session.heard(said("hide slack", from: 3)); #expect(r == [.act("hide slack", answering: false)]) }
    do { let r = session.heard(said("Stop!", from: 4)); #expect(r == [.stopAction]) }
    // It is over only once what ran has exited.
    #expect(session.phase == .stopping(.local))
    #expect(session.holdsEscape && !session.quiet)
    do { let r = session.escape(); #expect(r.isEmpty) }
    session.finished()
    #expect(session.phase == .listening)
}

@Test func aSentenceDuringALocalCommandRunsNext() throws {
    var session = started()
    _ = session.heard(said("open safari", from: 1))
    do { let r = session.heard(said("New tab.", from: 2)); #expect(r.isEmpty) }
    do { let r = session.heard(said("uh", from: 2.5)); #expect(r.isEmpty) }
    do { let r = session.next(); #expect(r == nil) }
    session.finished()
    do { let r = session.next(); #expect(r == .act("New tab", answering: false)) }
    #expect(session.phase == .working(.local))
    // One waits; a later one takes its place, and that is said. A leftover yes never waits.
    _ = session.heard(said("open mail", from: 4))
    do { let r = session.heard(said("open notes", from: 5)); #expect(r == [.skipped("open mail")]) }
    do { let r = session.heard(said("yes do it", from: 6)); #expect(r.isEmpty) }
    #expect(session.queued == "open notes")
    // "Stop" clears it too.
    _ = session.heard(said("stop", from: 7))
    session.finished()
    do { let r = session.next(); #expect(r == nil) }
    // Behind a question it runs after an answer, and not after half a minute without one.
    for lapses in [false, true] {
        var session = started()
        _ = session.heard(said("click send", from: 1))
        _ = session.heard(said("new tab", from: 2))
        _ = session.ask(.plan(try risky()), now: at(3))
        if lapses {
            let r = session.tick(now: at(33))
            #expect(r == [.skipped("new tab"), .answer(.plan(try risky()), yes: false)])
        } else { _ = session.heard(said("no", from: 5)) }
        session.finished()
        let next = session.next()
        #expect(next == (lapses ? nil : .act("new tab", answering: false)))
    }
    // The agent took over meanwhile: it is a correction, as anything said while it works.
    var agent = started()
    _ = agent.heard(said("find the file", from: 1))
    _ = agent.heard(said("the blue one", from: 2))
    _ = agent.delegate()
    do { let r = agent.agentStarted(); #expect(r == [.say("the blue one")]) }
}

@Test func naturalStopsAreStops() {
    for text in ["Stop.", "Stop, stop!", "stop now", "No, stop.", "Please stop.", "Stop it!", "stop that", "Wait, stop!",
                 "stop please", "Cancel that.", "no no stop", "stop right now"] {
        #expect(Session.isStop(Heard.words(text)), "\(text)")
        for work in [Session.Work.local, .agent] {
            var session = work == .agent ? working() : started()
            if work == .local { _ = session.heard(said("open safari", from: 1)) }
            let r = session.heard(said(text, from: 2))
            #expect(r == [.stopAction], "\(text)")
            #expect(session.phase == .stopping(work))
        }
    }
    for text in ["stop the music", "don't stop", "stopwatch", "click stop", "stop listening", "bus stop", "", "no"] {
        #expect(!Session.isStop(Heard.words(text)), "\(text)")
    }
    #expect(Session.isStopListening("please stop listening now"))
    #expect(!Session.isStopListening("stop listening to music"))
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
    do { let r = session.agentStarted(); #expect(r.isEmpty) }
    do { let r = session.speechStarted(now: at(2)); #expect(r == [.hold]) }
    #expect(session.holding == .speech)
    // Nothing is asked while it holds.
    do { let r = session.ask(.agent(1)); #expect(!r) }
    do { let r = session.heard(said("No, the other one.", from: 2)); #expect(r == [.say("No, the other one")]) }
    #expect(session.phase == .working(.agent) && session.holding == nil)
    // Nothing heard after all: it goes on.
    _ = session.speechStarted(now: at(3))
    do { let r = session.heard(said("", from: 3)); #expect(r == [.resume]) }
    // "Stop" stops only the action; the session stays.
    do { let r = session.heard(said("stop", from: 4)); #expect(r == [.stopAction]) }
    #expect(session.active)
    // Speech while nothing runs holds nothing.
    session.finished()
    do { let r = session.speechStarted(); #expect(r.isEmpty) }
}

@Test func aSecondSentenceUnderWayKeepsTheHold() {
    var session = working()
    _ = session.speechStarted()
    do { let r = session.speechStarted(); #expect(r.isEmpty) }
    do { let r = session.heard(said("the other one", from: 2)); #expect(r == [.say("the other one"), .hold]) }
    do { let r = session.heard(said("", from: 3)); #expect(r == [.resume]) }
}

@Test func aYesIsNeverACorrection() {
    var session = working()
    for text in ["Yes.", "yes do it", "yeah", "OK", "do it", "go ahead"] {
        _ = session.speechStarted()
        do { let r = session.heard(said(text, from: 2)); #expect(r == [.resume], "\(text)") }
    }
    do { let r = session.heard(said("yes but click the blue one", from: 3)); #expect(r == [.say("yes but click the blue one")]) }
    // Nor a request of its own, unless the agent asked something.
    session.finished(reply: "Done.")
    do { let r = session.heard(said("yes do it", from: 4)); #expect(r.isEmpty) }
}

@Test func usingTheMacHoldsTheAgentUntilTheUserSaysSomething() {
    var session = started()
    do { let r = session.userInput(); #expect(r.isEmpty) }
    _ = session.heard(said("find the file", from: 1))
    do { let r = session.userInput(); #expect(r.isEmpty) }
    _ = session.delegate()
    _ = session.agentStarted()
    do { let r = session.userInput(); #expect(r == [.hold]) }
    #expect(session.holding == .user)
    do { let r = session.userInput(); #expect(r.isEmpty) }
    // A cough, or a call that comes and goes, is not the user going on.
    _ = session.speechStarted()
    do { let r = session.heard(said("", from: 3)); #expect(r.isEmpty) }
    #expect(session.holding == .user)
    do { let r = session.microphone(busy: true); #expect(r.isEmpty) }
    #expect(session.holding == .call)
    do { let r = session.microphone(busy: false); #expect(r.isEmpty) }
    #expect(session.holding == .user)
    do { let r = session.heard(said("go on please", from: 5)); #expect(r == [.say("go on please")]) }
    #expect(session.holding == nil)
}

@Test func onlyALateShortExactYesApproves() throws {
    let yes: [(Heard, Bool)] = [
        (said("Yes.", from: 1.21), true),
        (said("yes, do it!", from: 5), true),
        (said("YES", from: 29.9), true),
        // The wait counts from the speech, not from the half second kept before it.
        (spoken("yes", at: 1.21), true),
        // Begun too soon after the question appeared, or before it.
        (said("yes", from: 1.19), false),
        (spoken("yes", at: 1.19), false),
        (said("yes", from: 0.5), false),
        (said("yes", from: -0.2), false),
        // Speech late enough, but with sound from before the question in it.
        (Heard("yes", started: at(-0.1), speech: at(1.5), ended: at(2)), false),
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
        if approves {
            #expect(effects == [.answer(.plan(try risky()), yes: true)], "\(sentence.text)")
            #expect(session.phase == .working(.local))
        } else {
            // Neither a yes nor a no: the question stays, and a proper yes still counts.
            #expect(effects == [.sayAgain], "\(sentence.text)")
            #expect(session.question == .plan(try risky()))
            let again = session.heard(spoken("Yes.", at: 9))
            #expect(again == [.answer(.plan(try risky()), yes: true)])
        }
    }
}

@Test func aYesAfterTheQuestionLapsedDoesNothing() throws {
    var session = started()
    _ = session.heard(said("click send", from: 0))
    _ = session.ask(.plan(try risky()), now: at(1))
    let late = session.heard(spoken("yes", at: 31.1))
    #expect(late == [.sayAgain])
    do { let r = session.tick(now: at(31.2)); #expect(r == [.answer(.plan(try risky()), yes: false)]) }
}

@Test func anEarlyYesToTheAgentIsNotForwarded() {
    var session = working()
    _ = session.ask(.agent(1), now: at(1))
    do { let r = session.heard(spoken("yes", at: 1.6)); #expect(r == [.sayAgain]) }
    #expect(session.question == .agent(1))
    // Other talk begun before the question is about something else.
    do { let r = session.heard(said("the blue one", from: 0.5)); #expect(r.isEmpty) }
    do { let r = session.heard(said("", from: 2)); #expect(r.isEmpty) }
    #expect(session.question == .agent(1))
    do { let r = session.heard(spoken("Yes", at: 4)); #expect(r == [.answer(.agent(1), yes: true)]) }
}

@Test func aStopBegunBeforeAQuestionClearsIt() throws {
    for ask in [Ask.desk(1), .plan(try risky()), .offer("x y", app: "Mail")] {
        var session = started()
        _ = session.heard(said("ask builder something", from: 0))
        _ = session.ask(ask, now: at(2))
        do { let r = session.heard(said("stop", from: 1)); #expect(r == [.answer(ask, yes: false), .stopAction]) }
        #expect(session.phase == .listening)
        do { let r = session.heard(said("yes", from: 5)); #expect(r.isEmpty) }
    }
}

@Test func withoutVoiceProcessingAYesIsNeverAccepted() throws {
    var session = started(echoFree: false)
    _ = session.heard(said("click send", from: 0))
    _ = session.ask(.plan(try risky()), now: at(1))
    do { let r = session.heard(said("yes", from: 5)); #expect(r == [.answer(.plan(try risky()), yes: false)]) }
    // Nor does a yes reach the agent as a correction then.
    var agent = working()
    agent.echoFree = false
    _ = agent.ask(.agent(1), now: at(1))
    do { let r = agent.heard(said("yes", from: 5)); #expect(r == [.answer(.agent(1), yes: false)]) }
}

@Test func oneYesAnswersOneQuestion() {
    var session = working()
    _ = session.ask(.agent(1), now: at(1))
    do { let r = session.heard(said("yes", from: 3)); #expect(r == [.answer(.agent(1), yes: true)]) }
    // The next question needs its own yes; the same sentence, or one begun before it, never answers it.
    _ = session.ask(.agent(2), now: at(4))
    do { let r = session.heard(said("yes", from: 3)); #expect(r == [.sayAgain]) }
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
    do { let r = session.tick(now: at(30)); #expect(r.isEmpty) }
    do { let r = session.tick(now: at(31)); #expect(r == [.answer(.offer("click send", app: "Mail"), yes: false)]) }
    #expect(session.phase == .listening)
    _ = session.heard(said("click send", from: 32))
    _ = session.ask(.plan(try risky()), now: at(33))
    #expect(session.holdsEscape)
    do { let r = session.escape(); #expect(r == [.answer(.plan(try risky()), yes: false)]) }
    #expect(!session.holdsEscape)
    do { let r = session.escape(); #expect(r.isEmpty) }
    // Questions go up only while something runs.
    do { let r = session.ask(.plan(try risky())); #expect(!r) }
}

@Test func escStopsWhatRunsAndIsTakenOnlyThen() {
    var session = started()
    #expect(!session.holdsEscape)
    _ = session.heard(said("find the file", from: 0))
    #expect(session.holdsEscape)
    _ = session.delegate()
    do { let r = session.escape(); #expect(r == [.stopAction]) }
    #expect(session.phase == .stopping(.agent))
}

@Test func twoQuietMinutesEndTheSessionButNotWhileItWorks() {
    var session = started()
    do { let r = session.tick(now: at(119)); #expect(r.isEmpty) }
    _ = session.heard(said("find the file", from: 100), now: at(100))
    _ = session.delegate()
    do { let r = session.tick(now: at(500)); #expect(r.isEmpty) }
    session.finished(now: at(500))
    do { let r = session.tick(now: at(619)); #expect(r.isEmpty) }
    do { let r = session.tick(now: at(620)); #expect(r == [.end]) }
    #expect(!session.active)
}

@Test func aCallPausesTheSession() {
    var session = working()
    do { let r = session.microphone(busy: true); #expect(r == [.hold]) }
    do { let r = session.heard(said("open safari now", from: 2)); #expect(r.isEmpty) }
    do { let r = session.speechStarted(); #expect(r.isEmpty) }
    do { let r = session.microphone(busy: false); #expect(r == [.resume]) }
    #expect(session.phase == .working(.agent) && session.holding == nil)
    // A sentence cut off by the call does not keep the agent held afterwards.
    do { let r = session.speechStarted(); #expect(r == [.hold]) }
    do { let r = session.microphone(busy: true); #expect(r.isEmpty) }
    do { let r = session.microphone(busy: false); #expect(r == [.resume]) }
    // Keys still work during a call.
    _ = session.microphone(busy: true)
    do { let r = session.escape(); #expect(r == [.stopAction]) }
}

@Test func aCallHoldsTheAgentWheneverItWouldGoToWork() {
    // The question lapses, or gets a no, during the call: held before the answer lets the agent go on.
    for lapses in [true, false] {
        var session = working()
        _ = session.ask(.agent(1), now: at(1))
        do { let r = session.microphone(busy: true); #expect(r.isEmpty) }
        do { let r = session.heard(said("yes", from: 5)); #expect(r.isEmpty) }
        let r = lapses ? session.tick(now: at(31)) : session.escape()
        #expect(r == [.hold, .answer(.agent(1), yes: false)])
        #expect(session.holding == .call)
        do { let r = session.microphone(busy: false); #expect(r == [.resume]) }
    }
    // It starts while a sentence is still looked at, which then goes to the agent.
    var session = started()
    _ = session.heard(said("find the file", from: 1))
    _ = session.microphone(busy: true)
    _ = session.delegate()
    do { let r = session.agentStarted(); #expect(r == [.hold]) }
    // What waited is not run in the middle of a call.
    var local = started()
    _ = local.heard(said("open safari", from: 1))
    _ = local.heard(said("new tab", from: 2))
    do { let r = local.microphone(busy: true); #expect(r == [.skipped("new tab")]) }
}

@Test func onlyAProcessWithAnInputDeviceIsACall() {
    func call(_ running: Bool = true, ours: Bool = false, devices: Int = 1) -> Bool {
        Microphone.Recorder(name: "x", running: running, ours: ours, devices: devices).takesTheMicrophone
    }
    #expect(call())
    // arkaudiod keeps input running all day, with no device.
    #expect(!call(devices: 0))
    #expect(!call(ours: true))
    #expect(!call(false))
}

@Test func aChangedMicrophoneIsANoAndLosesWhatWasSaid() {
    var session = working()
    _ = session.ask(.agent(1), now: at(1))
    do { let r = session.soundLost(); #expect(r == [.answer(.agent(1), yes: false)]) }
    #expect(!session.echoFree)
    session.echoFree = true
    _ = session.speechStarted()
    do { let r = session.soundLost(); #expect(r == [.resume]) }
    var idle = Session()
    do { let r = idle.soundLost(); #expect(r.isEmpty) }
}

private typealias Opening = Microphone.Opening

@Test func voiceProcessingInTimeIsAllThatIsOpened() {
    var opening = Opening(began: t0)
    func step(_ processed: Opening.State, _ plain: Opening.State = .none, using: Opening.Kind? = nil,
              at now: Double) -> Opening.Step? {
        opening.step(processed: processed, plain: plain, using: using, settled: true, now: t0 + .seconds(now))
    }
    do { let r = step(.none, at: -0.1); #expect(r == nil) }
    do { let r = step(.none, at: 0); #expect(r == .open(.processed)) }
    do { let r = step(.opening(since: t0), at: 1.9); #expect(r == nil) }
    // Running is not hearing.
    do { let r = step(.silent(since: at(1)), at: 1.9); #expect(r == nil) }
    do { let r = step(.sounding, at: 1.9); #expect(r == .use(.processed)) }
    do { let r = step(.sounding, using: .processed, at: 60); #expect(r == nil) }
}

@Test func aPlainMicrophoneFillsInForSlowVoiceProcessing() {
    var opening = Opening(began: t0)
    func step(_ processed: Opening.State, _ plain: Opening.State, using: Opening.Kind? = nil, settled: Bool = true,
              _ now: Double) -> Opening.Step? {
        opening.step(processed: processed, plain: plain, using: using, settled: settled, now: at(now))
    }
    let slow = Opening.State.opening(since: t0)
    _ = step(.none, .none, 0)
    do { let r = step(slow, .none, 2.1); #expect(r == .open(.plain)) }
    do { let r = step(slow, .opening(since: at(2.1)), 2.2); #expect(r == nil) }
    do { let r = step(slow, .sounding, 2.6); #expect(r == .use(.plain)) }
    do { let r = step(slow, .sounding, using: .plain, 8); #expect(r == nil) }
    // Never while someone speaks or a question is up; then voice processing takes over and the plain one goes.
    do { let r = step(.sounding, .sounding, using: .plain, settled: false, 8.1); #expect(r == nil) }
    do { let r = step(.sounding, .sounding, using: .plain, 8.2); #expect(r == .use(.processed)) }
    do { let r = step(.sounding, .sounding, using: .processed, 8.3); #expect(r == .close(.plain)) }
    // It never came: closed, and the session goes on without it.
    do { let r = step(.failed, .sounding, using: .plain, 9); #expect(r == .close(.processed)) }
    do { let r = step(.silent(since: at(8)), .sounding, using: .plain, 12.1); #expect(r == .close(.processed)) }
    do { let r = step(slow, .sounding, using: .plain, 30.1); #expect(r == .close(.processed)) }
    do { let r = step(.none, .sounding, using: .plain, 31); #expect(r == nil) }
}

@Test func aMicrophoneThatCannotOpenIsTriedAgainOnlyWhenNothingElseMayCome() {
    var opening = Opening(began: t0)
    func step(_ processed: Opening.State, _ plain: Opening.State, _ now: Double) -> Opening.Step? {
        opening.step(processed: processed, plain: plain, using: nil, settled: true, now: at(now))
    }
    _ = step(.none, .none, 0)
    // Voice processing failed: no reason to wait.
    do { let r = step(.failed, .none, 0.2); #expect(r == .open(.plain)) }
    do { let r = step(.opening(since: t0), .failed, 3); #expect(r == nil) }
    do { let r = step(.failed, .failed, 3); #expect(r == .again) }
    do { let r = step(.failed, .silent(since: at(1)), 5.1); #expect(r == .again) }
    // Started again: it has its time once more.
    opening.again(now: at(10))
    do { let r = step(.opening(since: at(10)), .none, 11); #expect(r == nil) }
    do { let r = step(.opening(since: at(10)), .none, 12.1); #expect(r == .open(.plain)) }
    // Given up for the session: only a plain one is opened.
    var without = Opening(began: t0, voiceProcessing: false)
    do {
        let r = without.step(processed: .none, plain: .none, using: nil, settled: true, now: t0)
        #expect(r == .open(.plain))
    }
}

@Test func aChangeVoiceProcessingCausedDoesNotOpenItAllOver() {
    func after(_ running: Bool, _ unchanged: Bool, same: Bool = true, restarts: Int = 0) -> Microphone.AfterChange {
        Microphone.afterChange(running: running, unchanged: unchanged, sameDevices: same, restarts: restarts)
    }
    #expect(after(true, true) == .keep)
    #expect(after(true, true, same: false, restarts: 9) == .keep)
    #expect(after(false, true) == .restart)
    #expect(after(true, false, restarts: 1) == .restart)
    // Other headphones, or an engine that will not stay up: a new one.
    #expect(after(false, true, same: false) == .reopen)
    #expect(after(false, true, restarts: 2) == .reopen)
}

@Test func listeningIsSaidOnlyOnceSoundKeepsArriving() {
    let beat = Microphone.Beat()
    #expect(!beat.steady(now: t0))
    beat.beat(t0)
    #expect(!beat.steady(now: at(0.1)))
    beat.beat(at(0.25))
    #expect(beat.steady(now: at(0.3)))
    #expect(!beat.steady(now: at(0.8)))
    beat.clear()
    #expect(beat.last == nil && !beat.steady(now: at(0.3)))
}

@Test func aSilentMicrophoneIsOpenedAgainButNotForever() {
    var health = Microphone.Health(opened: t0)
    #expect(!health.silent(last: nil, now: at(3)))
    #expect(health.silent(last: nil, now: at(5)))
    #expect(!health.silent(last: at(4), now: at(5.9)))
    #expect(health.silent(last: at(4), now: at(6.1)))
    for n in 0..<Microphone.Health.tries {
        #expect(health.struggling == (n >= 3))
        do { let r = health.reopen(now: at(10 + Double(n))); #expect(r) }
    }
    // Just opened: sound from before does not count, and it has time to begin.
    #expect(!health.silent(last: at(9), now: at(18)))
    do { let r = health.reopen(now: at(20)); #expect(!r) }
    do { let r = health.reopen(now: at(80)); #expect(r) }
}

@Test func soundWithoutASureTimeIsDropped() {
    #expect(Microphone.captured(ago: 0.1, now: t0) == t0 - .seconds(0.1))
    #expect(Microphone.captured(ago: 4.9, now: t0) == t0 - .seconds(4.9))
    #expect(Microphone.captured(ago: -0.01, now: t0) == t0)
    for ago in [nil, 5, 60, -2, Double.nan] { #expect(Microphone.captured(ago: ago, now: t0) == nil) }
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
    guard case let .ended(samples, begun, speech, ended) = events[1] else { Issue.record("no end"); return }
    // Two chunks before the speech are kept, and the sentence starts with them.
    #expect(begun == at(3 * step))
    #expect(speech == at(5 * step))
    #expect(samples.count == (2 + 1 + 4 + 3 + 3) * Sentences.chunk)
    #expect(abs((ended - at(Double(index) * step)) / .milliseconds(1)) < 1)
    // Cut at a minute.
    var long = Sentences()
    var cut = [Sentences.Event]()
    for n in 0..<(Sentences.longest / Sentences.chunk + 2) {
        cut += long.feed(chunk, probability: 0.9, at: at(Double(n) * step))
    }
    #expect(cut.count == 3)  // started, cut, and the rest begins the next sentence
    if case let .ended(samples, _, _, _) = cut[1] { #expect(samples.count <= Sentences.longest) }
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


@Test func whileSomethingRunsAShortSentenceWithStopStopsIt() {
    for text in ["stop typing", "Stop doing that!", "I said stop.", "Stop, stop, don't send it.", "no no please stop that now",
                 "can you stop", "Stop it. Stop the music.", "stop typing the video title"] {
        for work in [Session.Work.local, .agent] {
            var session = work == .agent ? working() : started()
            if work == .local { _ = session.heard(said("open safari", from: 1)) }
            _ = session.speechStarted()
            let r = session.heard(said(text, from: 2))
            #expect(r == [.stopAction], "\(text)")
            #expect(session.phase == .stopping(work))
        }
        var asking = working()
        _ = asking.ask(.agent(1), now: at(1))
        let r = asking.heard(said(text, from: 3))
        #expect(r == [.answer(.agent(1), yes: false), .stopAction], "\(text)")
    }
    for text in ["stop the music", "Stop the video", "stop my timer", "please stop the screen recording", "stop recording",
                 "stop playing music", "stop that song and open mail", "the stopwatch app",
                 "go to the page about the old bus stop and read me what it says there"] {
        #expect(!Session.stops(Heard.words(text)), "\(text)")
        var agent = working()
        let r = agent.heard(Heard(text, started: at(2), ended: at(3)))
        #expect(r == [.say(text)], "\(text)")
        var local = started()
        _ = local.heard(said("open safari", from: 1))
        _ = local.heard(said(text, from: 2))
        #expect(local.queued == text)
    }
}

@Test func waitKeepsTheAgentHeldUntilTheNextSentence() {
    for text in ["Wait.", "hold on", "Wait, wait!", "no, wait", "Hold on a second.", "just a moment"] {
        var session = working()
        _ = session.speechStarted()
        do { let r = session.heard(said(text, from: 2)); #expect(r.isEmpty, "\(text)") }
        #expect(session.holding == .user)
        // A cough does not end it; the next sentence does, a plain "go ahead" too.
        _ = session.speechStarted()
        do { let r = session.heard(said("", from: 3)); #expect(r.isEmpty) }
        var other = session
        do { let r = session.heard(said("go ahead", from: 4)); #expect(r == [.resume]) }
        do { let r = other.heard(said("the blue one", from: 4)); #expect(r == [.say("the blue one")]) }
        #expect(session.holding == nil && other.holding == nil)
    }
    // With more in it, it is a correction.
    var session = working()
    do { let r = session.heard(said("wait, the other one", from: 2)); #expect(r == [.say("wait, the other one")]) }
    // On a question it is no answer; if the question lapses the agent is still held.
    _ = session.ask(.agent(1), now: at(3))
    do { let r = session.heard(said("hold on", from: 5)); #expect(r.isEmpty) }
    var lapsed = session
    do { let r = session.heard(said("yes", from: 8)); #expect(r == [.answer(.agent(1), yes: true)]) }
    do { let r = lapsed.tick(now: at(33)); #expect(r == [.hold, .answer(.agent(1), yes: false)]) }
    // Said while the sentence is still looked at: never a request, and the agent starts held.
    var local = started()
    _ = local.heard(said("find the file", from: 1))
    do { let r = local.heard(said("hold on", from: 2)); #expect(r.isEmpty && local.queued == nil) }
    _ = local.delegate()
    do { let r = local.agentStarted(); #expect(r == [.hold]) }
    var idle = started()
    do { let r = idle.heard(said("hold on", from: 1)); #expect(r.isEmpty) }
}

@Test func aSlowMicrophoneIsKeptWhenSomethingChanges() {
    var health = Microphone.Health(opened: t0)
    // A change gives its next sound four seconds, but only once: changes without sound do not hide a dead one.
    health.settling(last: at(1), now: at(2))
    health.settling(last: at(1), now: at(5))
    #expect(!health.silent(last: at(1), now: at(5.9)))
    #expect(health.silent(last: at(1), now: at(6.1)))
    #expect(!health.struggling)
}

@Test func aFailedDeviceQueryIsACallOnlyForAWhile() {
    var devices = Microphone.Devices()
    func ask(_ id: UInt32, _ count: Int?) -> Int { devices.count(id, count) }
    // Never known: a call at first, not for good.
    for _ in 0..<Microphone.Devices.patience { let n = ask(1, nil); #expect(n == 1) }
    for _ in 0..<3 { let n = ask(1, nil); #expect(n == 0) }
    // Known: a slip keeps the last answer, for a call and for a helper without devices.
    do { let n = ask(1, 2); #expect(n == 2) }
    do { let n = ask(1, nil); #expect(n == 2) }
    do { let n = ask(2, 0); #expect(n == 0) }
    do { let n = ask(2, nil); #expect(n == 0) }
    devices.keep([1])
    do { let n = ask(2, nil); #expect(n == 1) }
}

/// Opening the microphone starts with a stop(). Nothing here opens one.
@MainActor @Test func aCallAlreadyOnStaysMutedWhenTheMicrophoneOpens() {
    let ear = Ear()
    ear.muted = true
    ear.stop()
    #expect(ear.muted)
}

/// A microphone closed before its turn never makes an engine. Nothing here opens one.
@Test func aMicrophoneClosedBeforeItOpensNeverOpens() async {
    let (_, source) = AsyncStream.makeStream(of: Mic.Chunk.self)
    for processed in [true, false] {
        let mic = Mic(id: 1, voiceProcessing: processed, source: source, level: { _, _ in }, changed: { _ in })
        mic.close()
        await #expect(throws: CancellationError.self) { try await mic.open() }
        #expect(await !mic.look().running)
    }
}

@MainActor @Test func aStopRightAfterAYesKeepsTheCommandFromStarting() async {
    let jobs = Jobs()
    var ran = false
    jobs.start { ran = true }
    jobs.cancel()
    await jobs.work?.value
    #expect(!ran)
    jobs.start { ran = true }
    await jobs.work?.value
    #expect(ran)
}

@Test func theMailShortcutThatSendsAsks() throws {
    func risky(_ key: String, _ app: String, _ bundle: String = "") throws -> Bool {
        try Plan(request: "x", batch: #"[{"action":"key","key":"\#(key)"}]"#, app: app, bundle: bundle).risky
    }
    #expect(try risky("super+shift+d", "Mail"))
    #expect(try risky("shift+super+d", "Post", "com.apple.mail"))
    #expect(try !risky("super+d", "Mail"))
    #expect(try !risky("super+shift+d", "Safari"))
}
