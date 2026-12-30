import AVFoundation
import FluidAudio
import Testing
import VoiceCore
@testable import wrangle_voice

struct PlaybackTests {
    @Test func missingProcessListIsNotIdle() {
        var devices = Microphone.Devices()
        for objects: [AudioObjectID]? in [nil, []] {
            let recording = MicWatch.otherRecording(&devices, objects: objects)
            #expect(recording == .unknown)
            #expect(recording.other == nil)
        }
    }

    @Test func rememberedSwitch() throws {
        let usual = ["--key", "ctrl+option+space"]
        #expect(try Launch(usual, test: false).echoFilter)
        let off = usual + ["--no-echo-filter"]
        #expect(try !Launch(LastOptions.args(LastOptions.toKeep(off)), test: false).echoFilter)
    }

    @Test func hostTimeOffsetsDriftAndGaps() {
        let start = ContinuousClock.now
        func time(_ sample: Int) -> ContinuousClock.Instant { start + .seconds(Double(sample) / 16_000) }
        var line = PlaybackTimeline()
        line.append([1, 2, 3, 4], at: start)
        line.append([5, 6, 7], at: time(4))
        #expect(line.samples(at: time(2), count: 4) == [3, 4, 5, 6])
        #expect(line.samples(at: time(-4), count: 4) == nil)
        line.append([10, 11], at: time(9))
        #expect(line.samples(at: time(4), count: 7) == nil)
        for drift in [-0.0001, 0.0001] {
            line = PlaybackTimeline()
            for i in 0..<1000 {
                let t = Int((Double(160 * i) * (1 + drift)).rounded())
                line.append([Float](repeating: Float(i), count: 160), at: time(t))
                if i > 0 {
                    let window = line.samples(at: time(t - 80), count: 160)
                    #expect(window?.first == Float(i - 1))
                    #expect(window?.last == Float(i))
                }
            }
        }
    }

    @MainActor private final class Fake {
        var reports = [PlaybackTap.Report]()
        var closes = 0, warnings = 0
        func waitForOpen(_ count: Int) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while reports.count < count && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(reports.count == count)
        }
        lazy var playback = Playback { [unowned self] report in
            reports.append(report)
            return { [unowned self] in closes += 1 }
        }
    }

    @MainActor @Test func liveSessionsCallsRefusalAndLateCallbacks() async {
        let fake = Fake(), mic: [Float] = [0.25, -0.0, 0.1]
        let playback = fake.playback
        playback.unavailable = { [unowned fake] in fake.warnings += 1 }
        playback.enabled = false
        playback.listen(true)
        #expect(fake.reports.isEmpty)
        playback.enabled = true
        playback.listen(true)
        playback.listen(true)
        #expect(fake.reports.count == 1)
        let start = ContinuousClock.now
        let raw = await playback.process(mic, at: start)
        #expect(raw.transcription.map(\.bitPattern) == mic.map(\.bitPattern))
        playback.listen(false)
        fake.reports[0](.failed)
        #expect(fake.warnings == 0)
        playback.listen(true)
        fake.reports[1](.failed)
        fake.reports[1](.failed)
        playback.listen(false)
        playback.listen(true)
        #expect(fake.closes == 2 && fake.reports.count == 3 && fake.warnings == 0)
        playback.listen(false)
    }

    @MainActor @Test func retriesAreBoundedPerSessionAndNoticeIsOnce() async throws {
        let fake = Fake(), playback = fake.playback
        playback.unavailable = { [unowned fake] in fake.warnings += 1 }
        for session in 0..<2 {
            playback.listen(true)
            for attempt in 0...3 {
                let expected = session * 4 + attempt + 1
                try #require(fake.reports.count == expected)
                fake.reports[expected - 1](.failed)
                playback.listen(true)
                #expect(fake.reports.count == expected)
                if attempt < 3 {
                    #expect(fake.warnings == session)
                    try await fake.waitForOpen(expected + 1)
                }
            }
            #expect(fake.warnings == 1)
            playback.listen(false)
        }
    }

    @MainActor @Test func missingAudioBudgetIsIndependentOfPieceSize() async {
        let fake = Fake(), playback = fake.playback, start = ContinuousClock.now - .seconds(5)
        playback.listen(true)
        let piece = [Float](repeating: 0.1, count: 512)
        fake.reports[0](.audio(piece, start))
        for i in 1...6 {
            _ = await playback.process(piece, at: start + .milliseconds(32 * i))
            #expect(fake.closes == (i == 6 ? 1 : 0))
        }
        playback.listen(false)
    }

    @MainActor @Test func intermittentMissesFlushThenReopenOnRawAudio() async throws {
        let fake = Fake(), playback = fake.playback, start = ContinuousClock.now - .seconds(5)
        playback.listen(true)
        let mic = [Float](repeating: 0.1, count: 1024)
        var count = 0
        for i in 0..<6 {
            let at = start + .milliseconds(i * 64)
            if i.isMultiple(of: 2) { fake.reports[0](.audio(mic, at)) }
            let audio = await playback.process(mic, at: at)
            count += audio.detector.count
            if i < 5 { #expect(fake.closes == 0) }
            else { #expect(audio.transcription.suffix(mic.count) == mic[...]) }
        }
        #expect(count == 6 * mic.count && playback.latency == 0)
        #expect(fake.closes == 1)
        try await fake.waitForOpen(2)
        playback.listen(false)
    }

    @MainActor @Test func bypassVotesSurviveMixedChunk() async {
        let fake = Fake(), playback = fake.playback, start = ContinuousClock.now
        playback.listen(true)
        var audio = await playback.process([0.1], at: start)
        audio.append(await playback.process([Float](repeating: 0.1, count: 479), at: start))
        let at = start + .milliseconds(30), samples = [Float](repeating: 0.1, count: 1024)
        fake.reports[0](.audio(samples, at))
        audio.append(await playback.process(samples, at: at))
        let ratios = audio.take(1024).ratios
        #expect(ratios.count > 3)
        #expect(Array(ratios.prefix(3)) == [1, 1, 1])
        playback.listen(false)
    }

    @MainActor @Test func lateReferenceDoesNotAccumulateLatency() async {
        let fake = Fake(), playback = fake.playback
        playback.listen(true)
        let start = ContinuousClock.now
        let mic = [Float](repeating: -0.0, count: 160)
        for i in 0..<100 {
            let at = start + .milliseconds(i * 10)
            fake.reports[0](.audio(mic, at - .milliseconds(100)))
            let raw = await playback.process(mic, at: at)
            #expect(raw.detector.map(\.bitPattern) == mic.map(\.bitPattern))
        }
        let elapsed = ContinuousClock.now - start
        print("Late reference: 100 × 10 ms in \(elapsed)")
        #expect(elapsed < .milliseconds(1300))
        playback.listen(false)
    }

    @MainActor @Test func silenceThenPermissionInSameSession() async {
        let fake = Fake(), playback = fake.playback, start = ContinuousClock.now
        playback.listen(true)
        let mic = [Float](repeating: 0.1, count: 1024)
        fake.reports[0](.audio(mic.map { _ in 0 }, start))
        let raw = await playback.process(mic, at: start)
        #expect(raw.transcription == mic)
        let later = start + .seconds(45)
        fake.reports[0](.audio(mic, later))
        _ = await playback.process(mic, at: later)
        #expect(playback.latency > 0)
        playback.listen(false)
    }

    @MainActor @Test func bypassReturnsAfterTheSpeakerTail() async {
        let fake = Fake(), playback = fake.playback, start = ContinuousClock.now
        playback.listen(true)
        let mic = (0..<1024).map { Float($0) / 4096 }
        var delivered = 0
        for i in 0..<10 {
            let at = start + .milliseconds(i * 64)
            fake.reports[0](.audio(i == 0 ? mic : mic.map { _ in 0 }, at))
            let result = await playback.process(mic, at: at)
            delivered += result.detector.count
            if i == 9 {
                #expect(result.detector == mic)
                #expect(result.transcription == mic)
            }
        }
        #expect(delivered == 10 * mic.count)
        playback.listen(false)
    }

    @MainActor @Test func routeSwitchFlushesAndStopCancelsReopen() async throws {
        let fake = Fake(), playback = fake.playback
        playback.listen(true)
        let at = ContinuousClock.now
        let samples = [Float](repeating: 0.1, count: 1024)
        fake.reports[0](.audio(samples, at))
        let a = await playback.process(samples, at: at)
        #expect(playback.latency > 0)
        fake.reports[0](.changed)
        let b = await playback.process(samples, at: at + .milliseconds(64))
        #expect(a.detector.count + b.detector.count == 2048)
        #expect(b.transcription.suffix(1024) == samples[...])
        try await fake.waitForOpen(2)
        fake.reports[1](.changed)
        playback.listen(false)
        try await Task.sleep(for: .milliseconds(450))
        #expect(fake.reports.count == 2 && fake.closes == 2)
    }

    @MainActor @Test func referenceHasNoPersistenceOrRecognizerSink() async throws {
        // Keep file, logging and recognizer dependencies out of the reference path,
        // including debug builds with tracing or --keep enabled.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/wrangle-voice")
        for name in ["PlaybackTap", "Playback", "PlaybackFilter"] {
            let source = try String(contentsOf: root.appending(path: name + ".swift"), encoding: .utf8)
            if name == "PlaybackTap" {
                let launch = try #require(source.range(of: "try child.run()"))
                #expect(source[..<launch.lowerBound].contains("guard (try? Seal.own()) != nil else { return false }"))
            }
            for sink in ["FileHandle", "FileManager", ".write(", "print(", "trace(", "Logger(", "Hearing.", "Recognition(", "URLSession"] {
                #expect(!source.contains(sink))
            }
        }
        let fake = Fake(), playback = fake.playback
        playback.listen(true)
        let at = ContinuousClock.now
        let zero = [Float](repeating: 0, count: 1024)
        fake.reports[0](.audio([Float](repeating: 0.3, count: 1024), at))
        let audio = await playback.process(zero, at: at)
        #expect(audio.transcription.allSatisfy { abs($0) < 0.0001 })
        playback.listen(false)
        #expect(playback.latency == 0)
    }

    /// VM only: independent recordings on headphones or an isolated microphone.
    @MainActor @Test func playbackWithoutEcho() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let voice = env["WRANGLE_NO_ECHO_MIC"], let player = env["WRANGLE_NO_ECHO_PLAYER"] else { return }
        func read(_ path: String) throws -> [Float] {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length)))
            try file.read(into: buffer)
            return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        }
        let mic = try read(voice), ref = try read(player)
        let count = min(mic.count, ref.count)
        let filter = PlaybackFilter()
        var result = filter.process(microphone: Array(mic.prefix(count)), reference: Array(ref.prefix(count)))
        result.append(filter.finish())
        let vad = try await VadManager()
        var raw = await SplitDetector(vad), clean = await SplitDetector(vad)
        var original = 0, filtered = 0
        for i in stride(from: 0, through: count - Sentences.chunk, by: Sentences.chunk) {
            let input = Array(mic[i..<i+Sentences.chunk]), part = result.take(Sentences.chunk)
            if try await raw.detect(input, input, [], speaking: true) >= Sentences.threshold { original += 1 }
            if try await clean.detect(part.strong, part.speech, part.ratios, speaking: true) >= Sentences.threshold {
                filtered += 1
            }
        }
        print("No echo: voiced chunks raw \(original), filtered \(filtered)")
        #expect(original > 0 && filtered * 10 >= original * 9 && clean.keep)
    }

    /// VM only: feed a 16 kHz mono file, with simulated 50 ms speaker delay, through
    /// the same session, timestamps, alignment, split and framing as the live ear.
    @MainActor @Test func filePlayback() async throws {
        guard let path = ProcessInfo.processInfo.environment["WRANGLE_ECHO_TEST_WAV"] else { return }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length)))
        try file.read(into: buffer)
        let reference = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        let mic = [Float](repeating: 0, count: 800) + reference.map { $0 * 0.4 }
        let fake = Fake(), playback = fake.playback, start = ContinuousClock.now
        playback.listen(true)
        let vad = try await VadManager()
        var filtered = await SplitDetector(vad), raw = await SplitDetector(vad)
        var rawSpeech = 0, keptSpeech = 0, index = 0
        var pending = PlaybackFilter.Audio(), input = 0.0, output = 0.0
        for i in stride(from: 0, to: reference.count - 1024, by: 1024) {
            let at = start + .seconds(Double(i) / 16_000)
            fake.reports[0](.audio(Array(reference[i..<i+1024]), at))
            pending.append(await playback.process(Array(mic[i..<i+1024]), at: at))
            if pending.detector.count >= Sentences.chunk {
                let chunk = pending.take(Sentences.chunk)
                let original = Array(mic[index..<index+Sentences.chunk])
                index += Sentences.chunk
                let plain = try await raw.detect(original, original, [], speaking: false)
                let clean = try await filtered.detect(chunk.strong, chunk.speech, chunk.ratios, speaking: false)
                if i > 80_000 {
                    if plain >= Sentences.threshold { rawSpeech += 1 }
                    if clean >= Sentences.threshold && filtered.keep { keptSpeech += 1 }
                    input += original.reduce(0.0) { $0 + Double($1 * $1) }
                    output += chunk.strong.reduce(0.0) { $0 + Double($1 * $1) }
                }
            }
        }
        playback.listen(false)
        print("File test: voiced chunks after warmup, raw \(rawSpeech), kept \(keptSpeech)")
        #expect(rawSpeech > 0 && keptSpeech == 0)
        #expect(input > 0 && output < input * 0.1)
    }
}
