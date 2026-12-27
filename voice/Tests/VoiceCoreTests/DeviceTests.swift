import Foundation
import Testing
@testable import VoiceCore

private let t = ContinuousClock.now
private func said(_ text: String, at seconds: Int = 0) -> Heard {
    Heard(text, started: t + .seconds(seconds), ended: t + .seconds(seconds + 1))
}
private let refused = DeviceReply(message: "Unavailable.", waiting: false, mac: false)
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
        #expect(session.device.query(said(text)) != nil, "\(text)")
        #expect(session.request(in: text) == nil, "\(text)")
        checked += 1
    }
    #expect(checked == 100)
}

@Test func preflightDoesNotPlanOrHandOverOnFailure() {
    var session = Session()
    _ = session.toggle(now: t)
    for text in [prefix, "I phone mini", "On my i-pad open Notes", "Um, on my iPhone, mini, open Mail",
                 "open Mail on my iPhone mini", "switch to my i-phone mini"] {
        #expect(session.request(in: text) == nil)
        #expect(session.device.query(said(text)) != nil)
    }
    #expect(session.request(in: "open Notes") == "open Notes")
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
    #expect(session.device.query(next) == ["open Settings", prefix])
    let result = session.heard(next, device: refused)
    #expect(result == [.device(refused)])
    #expect(session.device.query(next) == nil)
    _ = session.heard(said(prefix), device: held)
    #expect(session.device.query(said("open Settings", at: 6)) == nil)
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
    for word in ["stop", "yes", "no", "stop listening"] { #expect(session.device.query(said(word)) == nil) }
    #expect(session.device.query(said("go back", at: 119)) == ["go back", "On my iPhone mini"])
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
