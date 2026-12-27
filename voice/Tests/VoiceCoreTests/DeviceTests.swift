import Foundation
import Testing
@testable import VoiceCore

private let t = ContinuousClock.now
private func said(_ text: String, at seconds: Int = 0) -> Heard {
    Heard(text, started: t + .seconds(seconds), ended: t + .seconds(seconds + 1))
}
private let refused = DeviceReply(message: "Unavailable.", waiting: false, mac: false)
private let continued = DeviceReply(message: "Unavailable.", waiting: false, mac: false, continuation: true)
private let prefix = "On my iPhone mini,"

@Test func everyDeviceInTheRubyTableIsCheckedBeforePlanning() throws {
    let root = (0..<4).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    let file = root.appending(path: "test/fixtures/phone_words.txt")
    let rows = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
    var session = Session()
    _ = session.toggle(now: t)
    var checked = 0
    for row in rows.prefix(while: { $0 != "[ordinary]" }) where !row.hasPrefix("[") {
        let text = String(row)
        #expect(session.device.query(said(text), in: session) != nil, "\(text)")
        #expect(session.request(in: text) == nil, "\(text)")
        checked += 1
    }
    #expect(checked == 192)
}

@Test func preflightDoesNotPlanOrHandOverOnFailure() {
    var session = Session()
    _ = session.toggle(now: t)
    for text in [prefix, "I phone mini", "On my i-pad open Notes", "Um, on my iPhone, mini, open Mail",
                 "open Mail on my iPhone mini", "switch to my i-phone mini"] {
        #expect(session.request(in: text) == nil)
        #expect(session.device.query(said(text), in: session) != nil)
    }
    #expect(session.request(in: "open Notes") == "open Notes")
    for text in ["open Notes", "click Save", "search for cases", "then tap General"] {
        #expect(session.device.query(said(text), in: session) == nil)
    }
    #expect(DeviceReply.read("", status: 0, expecting: false) == nil)
    for status: Int32 in [0, 2, 7, 8, 9, 12] {
        #expect(DeviceReply.read("", status: status, expecting: true) != nil)
    }
    #expect(!Plan.handsOver(12, direct: true))
    let json = #"{"message":"Unavailable.","waiting":false,"mac":false}"#
    #expect(DeviceReply.read(json, status: 12, expecting: false) == refused)
}

@Test func prefixWaitsForOneRequestBySpeechTimeEvenIfRecognitionIsSlow() {
    var session = Session()
    _ = session.toggle(now: t)
    let held = DeviceReply(message: "Unavailable.", waiting: true, mac: false)
    _ = session.heard(said(prefix), device: held, now: t)
    #expect(session.request(in: "open Settings") == nil)
    _ = session.speechStarted(now: t + .seconds(4))
    _ = session.tick(now: t + .seconds(8))
    let next = said("open Settings", at: 4)
    #expect(session.device.query(next, in: session) == .refuse(continued))
    let result = session.heard(next, device: continued)
    #expect(result == [.device(continued)])
    #expect(session.device.query(next, in: session) == nil)
    _ = session.heard(said(prefix), device: held)
    #expect(session.device.query(said("open Settings", at: 6), in: session) == nil)
    _ = session.tick(now: t + .seconds(6))
    #expect(session.request(in: "open Settings") == "open Settings")
}

@Test func noModeWithoutConnectionAndNoStickyPhoneOutsideTheSession() {
    var session = Session()
    _ = session.toggle(now: t)
    _ = session.heard(said("Use my iPhone mini"), device: refused, now: t)
    #expect(session.device.label == nil)
    session.device.connected(at: t)
    #expect(session.device.label?.contains("iPhone mini") == true)
    #expect(session.request(in: "open Notes") == nil)
    for word in ["stop", "yes", "no", "stop listening"] { #expect(session.device.query(said(word), in: session) == nil) }
    #expect(session.device.query(said("go back", at: 119), in: session) == .check(["go back", "On my iPhone mini"]))
    _ = session.heard(said("go back", at: 119), device: refused, now: t + .seconds(120))
    _ = session.tick(now: t + .seconds(121))
    #expect(session.device.label != nil)
    _ = session.tick(now: t + .seconds(240))
    #expect(session.device.label == nil)
    _ = session.toggle(now: t)
    session.device.connected(at: t)
    _ = session.heard(said("back to my Mac"), device: DeviceReply(message: "Mac", waiting: false, mac: true))
    #expect(session.device.label == nil)
    session.device.connected(at: t)
    session.end()
    #expect(session.device.label == nil)
}

private func afterPhone(agent: Bool, asking: Bool = false, waiting: Bool = true) -> Session {
    var session = Session(echoFree: true)
    _ = session.toggle(now: t)
    if agent {
        _ = session.heard(said("find the file"))
        _ = session.delegate()
        _ = session.agentStarted()
        if asking { _ = session.ask(.agent(42), now: t) }
    }
    let reply = DeviceReply(message: refused.message, waiting: waiting, mac: false)
    _ = session.heard(said(waiting ? prefix : prefix + " open Settings"), device: reply)
    return session
}

@Test func cutRequestsOnlyKeepObviousContinuationsAfterACompleteCommand() {
    for agent in [true, false] {
        let s = afterPhone(agent: agent, waiting: false)
        for start in ["and", "then", "and then", "also", "Um, and", "uh, okay, then"] {
            let next = said(start + " tap General", at: 2)
            #expect(s.device.query(next, in: s) == .refuse(continued))
            #expect(s.request(in: next.text) == nil)
        }
        #expect(s.device.query(said("open Mail", at: 2), in: s) == nil)
        #expect(s.device.query(said("then tap General", at: 6), in: s) == nil)
    }
}

@Test func controlsAndAnswersBypassTheHeldAddress() {
    for asking in [true, false] {
        let s = afterPhone(agent: true, asking: asking)
        for words in ["wait", "hold on", "pause", "stop typing", "I said stop", "no don't do that",
                      "don't do that", "yes", "no", "no thanks", "no, use the other one", "don’t click Save"] {
            let next = said(words, at: 2)
            #expect(s.device.query(next, in: s) == nil)
            var working = s
            _ = working.speechStarted()
            let effects = working.heard(next)
            if Session.stops(next.words) { #expect(effects.contains(.stopAction)) }
            else if Session.holdsAgent(next.words) { #expect(!effects.contains(.resume)) }
            else if asking { #expect(working.question == nil) }
        }
        for text in ["open Settings", "use the other one", "and tap General"] {
            let next = said(text, at: 2)
            #expect(s.device.query(next, in: s) == .refuse(continued))
            var working = s
            #expect(working.heard(next, device: continued) == [.device(continued)])
            #expect(working.phase == s.phase)
        }
        #expect(s.device.query(said("stop typing on my phone", at: 2), in: s) == nil)
    }
    let s = afterPhone(agent: false)
    #expect(s.device.query(said("pause", at: 2), in: s) == .refuse(continued)) // Otherwise a Mac playback action.
    for words in ["wait", "hold on", "stop", "yes", "no", "nope"] {
        #expect(s.device.query(said(words, at: 2), in: s) == nil)
    }
}

@Test func correctionsReachTheAgentRatherThanTheHeldAddress() {
    for waiting in [true, false] {
        for asking in [true, false] {
            let s = afterPhone(agent: true, asking: asking, waiting: waiting)
            for words in ["wait, don't do that", "oh no, don't", "um, don't do that", "please don't", "do not do that",
                          "actually no", "never mind", "nevermind", "not that one", "and don't do that", "wait, no, the other one"] {
                let next = said(words, at: 2)
                #expect(s.device.query(next, in: s) == nil, "\(words)")
                var working = s
                #expect(!working.heard(next).contains { if case .device = $0 { true } else { false } }, "\(words)")
            }
            for words in ["and note the time", "actually, and open Settings", "then notify Bob"] {
                let next = said(words, at: 2)
                if waiting || !words.hasPrefix("actually") { #expect(s.device.query(next, in: s) == .refuse(continued), "\(words)") }
            }
        }
    }
}

@Test func heldAddressCannotAnswerAnAgentsLastReply() {
    var s = afterPhone(agent: true)
    s.finished(reply: "Which one?", now: t)
    let next = said("open Settings", at: 2)
    #expect(s.device.query(next, in: s) == .refuse(continued))
    #expect(s.heard(next, device: continued) == [.device(continued)])
    #expect(s.asked)
}

@Test func andWaitHoldsTheAgentAfterACompleteRefusal() {
    var s = afterPhone(agent: true, waiting: false)
    let wait = said("and wait", at: 2)
    #expect(s.device.query(wait, in: s) == nil)
    #expect(s.heard(wait) == [.hold])
    #expect(s.holding == .user)
    let next = said("Um, and tap General", at: 4)
    #expect(s.device.query(next, in: s) == .refuse(continued))
    _ = s.heard(next, device: continued)
    #expect(s.device.query(said("also open Mail", at: 6), in: s) == nil)
}

@Test func waitingDoesNotConsumeTheAddressOrExtendItsDeadline() {
    for control in ["wait", "hold on", "and wait", "then hold on", "and then pause"] {
        var s = afterPhone(agent: true)
        let wait = said(control, at: 2)
        #expect(s.device.query(wait, in: s) == nil)
        _ = s.heard(wait)
        #expect(s.holding == .user)
        let next = said("open Settings", at: 4)
        #expect(s.device.query(next, in: s) == .refuse(continued))
        _ = s.heard(next, device: continued)
        #expect(s.device.query(said("then tap General", at: 5), in: s) == .refuse(continued))
        #expect(s.device.query(said("then tap General", at: 6), in: s) == nil)
    }
}

@Test func macOverrideActsOnOnlyTheRemainder() {
    var s = afterPhone(agent: false)
    let next = said("On my Mac, open Mail", at: 2)
    #expect(s.device.query(next, in: s) == .check([next.text], fallback: continued))
    let reply = DeviceReply(message: "Mac", waiting: false, mac: true, request: "open Mail")
    let effects = s.heard(next, device: reply)
    #expect(effects == [.act("open Mail", answering: false)])
    var asking = afterPhone(agent: true, asking: true)
    let yes = DeviceReply(message: "Mac", waiting: false, mac: true, request: "yes")
    let answer = asking.heard(said("On my Mac, yes", at: 2), device: yes)
    #expect(!answer.contains(.answer(.agent(42), yes: true)))
}

@Test func deviceTimeoutFailsClosedAndDoesNotBlockTheNextCheck() async {
    let child = Process()
    child.executableURL = URL(filePath: "/bin/sleep")
    child.arguments = ["10"]
    let start = ContinuousClock.now
    let result = await DeviceReply.check { child }
    #expect(result == DeviceReply.failure)
    #expect(start.duration(to: .now) < .seconds(4))
    let next = Process()
    next.executableURL = URL(filePath: "/usr/bin/true")
    let ordinary = await DeviceReply.check { next }
    #expect(ordinary == nil)
    #expect(!child.isRunning)
}

@Test func slowSealCheckFailsClosedBeforeLaunch() async {
    let start = ContinuousClock.now
    let result = await DeviceReply.check {
        try await Task.detached { try await Task.sleep(for: .seconds(5)) }.value
        return Process()
    }
    #expect(result == DeviceReply.failure)
    #expect(start.duration(to: .now) < .seconds(4))
}

@Test func phoneSpeechDoesNotSteerAnswerOrReplaceQueuedMacWork() {
    var session = Session()
    _ = session.toggle(now: t)
    _ = session.heard(said("find the file"))
    _ = session.heard(said("open Mail"))
    let phone = said("on my iPhone mini, tap General")
    let local = session.heard(phone, device: refused)
    #expect(local == [.device(refused)])
    #expect(session.queued == "open Mail")
    _ = session.delegate()
    _ = session.agentStarted()
    _ = session.speechStarted()
    let working = session.heard(phone, device: refused)
    #expect(working == [.resume, .device(refused)])
    #expect(session.phase == .working(.agent))
    _ = session.ask(.agent(42), now: t)
    let asking = session.heard(phone, device: refused)
    #expect(asking == [.device(refused)])
    #expect(session.question == .agent(42))
}
