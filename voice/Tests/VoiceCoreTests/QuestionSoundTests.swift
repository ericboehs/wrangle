import Testing
@testable import VoiceCore
@testable import wrangle_voice

@Test func openOutputNeedsCompleteAuthorizedSilence() {
    let activity = PlaybackActivity(), start = ContinuousClock.now, end = start + .seconds(1)
    activity.beginQuestion(start)
    func answer(_ authorized: Bool = true) -> Sound {
        activity.decision(output: "Player", since: start, through: end, authorized: authorized, now: end)
    }
    #expect(answer() == .unknown)
    activity.append(Array(repeating: 0, count: 16_000), at: start)
    #expect(answer(false) == .unknown)
    #expect(answer() == .quiet)
    activity.reset()
    activity.append(Array(repeating: 0, count: 7_999), at: start)
    activity.append(Array(repeating: 0, count: 8_000), at: start + .milliseconds(500))
    #expect(answer() == .unknown)
}

@Test func quietAndLatePlaybackBlockButHintExpires() {
    for index in [400, 15_999] {
        let activity = PlaybackActivity(), start = ContinuousClock.now, end = start + .seconds(1)
        activity.beginQuestion(start)
        var samples = [Float](repeating: 0, count: 16_000)
        samples[index] = 0.0003
        activity.append(samples, at: start)
        let onset = start + .seconds(Double(index) / 16_000)
        #expect(activity.audible(since: start, now: onset))
        #expect(!activity.audible(since: start, now: onset + .seconds(1)))
        #expect(activity.decision(output: "Player", since: start, through: end, authorized: true, now: end) == .playing("Player"))
    }
}
