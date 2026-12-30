import Testing
@testable import VoiceCore

@Test func roomLevelOnlyStartsWorkAndRenewedSoundVoidsIt() {
    var cut = Sentences()
    let voice = [Float](repeating: 0.1, count: Sentences.chunk)
    let frame = [Float](repeating: 0, count: Sentences.frame)
    _ = cut.feed(voice, probability: 1, at: .now)
    for n in 1...3 {
        for i in 1...4 {
            let event = cut.watch(frame)
            #expect(event == (i == 4 && n <= 2 ? .start : nil))
        }
        #expect(cut.finishPause() == nil)
        #expect(cut.watch([Float](repeating: 0.01, count: Sentences.frame)) == .sound)
        #expect(!cut.settled)
    }
    #expect(cut.sofar == voice)
    cut.reset()
    #expect(!cut.settled)
}

@Test func waitThroughLongHesitationsAndCheckThePartialFrame() {
    var cut = Sentences()
    _ = cut.feed([Float](repeating: 1, count: Sentences.chunk), probability: 1, at: .now)
    for _ in 0..<25 {
        _ = cut.watch([Float](repeating: 0, count: Sentences.frame))
        #expect(!cut.settled)
    }
    _ = cut.watch([Float](repeating: 0, count: Sentences.frame))
    #expect(cut.settled)
    #expect(cut.watch([0.4]) == .sound)
    #expect(!cut.settled)
}
