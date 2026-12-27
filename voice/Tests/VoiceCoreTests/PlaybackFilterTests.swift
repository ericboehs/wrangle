import Foundation
import Testing
@testable import wrangle_voice

struct PlaybackFilterTests {
    @Test func bypassIsImmediateAndExact() {
        let filter = PlaybackFilter()
        var noise = Noise()
        for n in [1, 159, 1024, 37] {
            let x = (0..<n).map { _ in noise.next() }
            let output = filter.process(microphone: x, reference: x.map { _ in 0 })
            #expect(output.detector == x)
            #expect(output.transcription == x)
            if n == 159 { #expect(output.evidence.first?.end == 159) }
        }
        #expect(filter.finish().detector.isEmpty)
    }

    @Test func tonalBypassUsesOnlyMicrophoneAndRequiresCompleteReference() {
        let tone = (0..<4096).map { 0.1 * sin(Float($0) * 0.1) }
        let mic = tone.map { $0 / 2 }
        let clean = tone.map { _ in Float.zero }
        var audio = PlaybackFilter.Audio(detector: clean, transcription: clean, microphone: mic, render: tone)
        #expect(audio.take(4096).speech == mic)
        var missing = tone
        missing[3000] = .nan
        #expect(!PlaybackFilter.tonal(missing[...]))
        #expect(!PlaybackFilter.tonal(clean[...]))
        var noise = Noise()
        #expect(!PlaybackFilter.tonal(tone.map { _ in noise.next() }[...]))
    }

    @Test func partialFramesAndFlush() {
        var noise = Noise()
        let x = (0..<16381).map { _ in noise.next() * 0.04 }
        let y = [Float](repeating: 0, count: 400) + x.dropLast(400)
        func run(_ size: Int) -> ([Float], [Float]) {
            let filter = PlaybackFilter()
            var a = [Float](), b = [Float]()
            for i in stride(from: 0, to: x.count, by: size) {
                let end = min(x.count, i + size)
                let output = filter.process(microphone: Array(y[i..<end]), reference: Array(x[i..<end]))
                a += output.detector; b += output.transcription
                #expect(a.count == b.count)
                #expect(end - a.count < 384)
            }
            let tail = filter.finish()
            a += tail.detector; b += tail.transcription
            #expect(a.count == x.count)
            #expect(b.count == x.count)
            #expect(a != b)
            return (a, b)
        }
        let whole = run(x.count), chunked = run(731)
        #expect(whole.0 == chunked.0)
        #expect(whole.1 == chunked.1)
    }

    @Test func missingFramesAndVoiceVotes() {
        let filter = PlaybackFilter()
        let x = [Float](repeating: 0.01, count: 1024)
        _ = filter.process(microphone: x, reference: x)
        let gap = filter.process(microphone: x, reference: nil)
        #expect(!gap.evidence.isEmpty)
        #expect(gap.evidence.allSatisfy { $0.ratio == 0 })
        let rejected = PlaybackFilter.vote(strong: 0.1, sensitive: 0.9, ratios: [1, 0.1])
        #expect(rejected.votes == 0)
        let independent = PlaybackFilter.vote(strong: 0.1, sensitive: 0.9, ratios: [1, 0.5])
        #expect(independent.votes == 2)
        #expect(!PlaybackFilter.keep(votes: 15))
        #expect(PlaybackFilter.keep(votes: 16))
    }
}
