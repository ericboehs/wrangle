import Foundation
import Testing
@testable import VoiceCore

private let t0 = ContinuousClock.now
private func at(_ seconds: Double) -> ContinuousClock.Instant { t0 + .seconds(seconds) }
private func said(_ text: String, from: Double) -> Heard { Heard(text, started: at(from), ended: at(from + 0.6)) }
private func agent() -> Session {
    var session = Session(echoFree: true)
    _ = session.toggle(now: t0)
    _ = session.heard(said("cancel the garden club", from: 0))
    _ = session.delegate()
    _ = session.agentStarted()
    return session
}

@Test func onlyTheWholeSentenceSwitchesFullAuto() {
    for text in ["Full auto on.", "Turn on full auto mode, please", "Full auto", "Stop asking me"] { #expect(FullAuto.command(text) == true) }
    for text in ["Full auto off", "Turn off full auto.", "Ask me again", "Full auto of.", "Fullauto off", "Okay, stop full auto now", "Turn of full auto", "Disable full auto mode"] { #expect(FullAuto.command(text) == false) }
    for text in ["Open the full auto page", "She said full auto on", "Search for full auto", "Stop", "Yes", "Auto", "Don't turn on full auto", "Search for full auto off", "Full auto office"] {
        #expect(FullAuto.command(text) == nil)
    }
}

@Test func fullAutoStartsOffAndEndsAfterAnIdleHour() {
    var auto = FullAuto()
    #expect(!auto.isOn(now: t0))
    auto.used(now: t0)
    #expect(!auto.isOn(now: t0))
    auto.set(true, now: t0)
    #expect(auto.isOn(now: at(3599)))
    #expect(!auto.isOn(now: at(3600)))
    auto.used(now: at(3000))
    #expect(auto.isOn(now: at(6000)))
    auto.used(now: at(7000))
    #expect(!auto.isOn(now: at(7000)))
    auto.set(true, now: at(7000))
    auto.set(false, now: at(7001))
    #expect(!auto.isOn(now: at(7002)))
}

@Test func fullAutoAnswersTheQuestionOnceAndNothingElse() {
    var session = agent()
    #expect(session.approveAutomatically().isEmpty)
    let asks = session.ask(.agent(7), now: at(1))
    #expect(asks)
    let yes = session.approveAutomatically()
    #expect(yes == [.answer(.agent(7), yes: true)])
    #expect(session.phase == .working(.agent))
    #expect(session.approveAutomatically().isEmpty)
}

@Test func speechComesBeforeFullAuto() {
    var session = agent()
    _ = session.ask(.agent(7), now: at(1))
    _ = session.speechStarted(now: at(1.1))
    #expect(session.approveAutomatically().isEmpty)
    let stop = session.heard(said("stop", from: 1.1))
    #expect(stop == [.answer(.agent(7), yes: false), .stopAction])
    #expect(session.approveAutomatically().isEmpty)
}

@Test func waitAndACallHoldFullAuto() {
    var session = agent()
    _ = session.ask(.agent(7), now: at(1))
    _ = session.speechStarted(now: at(1.1))
    _ = session.heard(said("wait", from: 1.1))
    #expect(session.approveAutomatically().isEmpty)
    var call = agent()
    _ = call.ask(.agent(8), now: at(1))
    _ = call.microphone(busy: true, now: at(1.2))
    #expect(call.approveAutomatically().isEmpty)
}

@Test func switchingItIsNoAnswer() {
    var session = agent()
    _ = session.ask(.agent(7), now: at(1))
    _ = session.speechStarted(now: at(1.1))
    #expect(session.tookSetting(now: at(2)).isEmpty)
    #expect(session.question == .agent(7))
    let yes = session.approveAutomatically()
    #expect(yes == [.answer(.agent(7), yes: true)])
}

@Test func forgettingEverythingStillAsks() {
    var session = Session(echoFree: true)
    _ = session.toggle(now: t0)
    _ = session.heard(said("forget everything", from: 0))
    let asks = session.ask(.forgetEverything, now: at(1))
    #expect(asks)
    #expect(session.approveAutomatically().isEmpty)
}
