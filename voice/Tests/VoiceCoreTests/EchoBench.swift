import Accelerate
import CoreML
import FluidAudio
import Foundation
import Testing
import VoiceCore
@testable import wrangle_voice

struct EchoTrial {
    let index: Int, name: String, microphone: [Float], reference: [Float], expected: String, start: Int

    let missing: Range<Int>?
    init(_ i: Int, _ name: String, _ mic: [Float], _ ref: [Float], _ expected: String, _ start: Int = 0, missing: Range<Int>? = nil) {
        self.missing = missing
        index = i; self.name = name; microphone = mic; reference = ref; self.expected = expected; self.start = start
    }
}

// Explicit, local test libraries only. Never linked into the application or loaded by normal tests.
private struct Adapter {
    typealias Create = @convention(c) () -> OpaquePointer
    typealias Destroy = @convention(c) (OpaquePointer) -> Void
    typealias Frame = @convention(c) (OpaquePointer, UnsafePointer<Float>, UnsafePointer<Float>, UnsafeMutablePointer<Float>) -> Void
    let create: Create, destroy: Destroy, frame: Frame
    let delay: Int

    init(_ path: String, delay: Int) throws {
        let library = try #require(dlopen(path, RTLD_NOW | RTLD_LOCAL))
        create = unsafeBitCast(try #require(dlsym(library, "create_filter")), to: Create.self)
        destroy = unsafeBitCast(try #require(dlsym(library, "destroy_filter")), to: Destroy.self)
        frame = unsafeBitCast(try #require(dlsym(library, "process_frame")), to: Frame.self)
        self.delay = delay
    }

    func clean(_ trial: EchoTrial) -> [Float] {
        let state = create()
        defer { destroy(state) }
        let n = trial.microphone.count
        let padding = [Float](repeating: 0, count: 320)
        var output = [Float](repeating: 0, count: n + 480)
        // Compensate the measured impulse delay for scoring, not for CPU or latency accounting.
        (trial.microphone + padding).withUnsafeBufferPointer { mic in
            (trial.reference + padding).withUnsafeBufferPointer { ref in
                output.withUnsafeMutableBufferPointer { out in
                    var first: Int?
                    for i in stride(from: 0, to: n + delay, by: 160) {
                        let x = ref.baseAddress! + i, y = mic.baseAddress! + i
                        if first == nil, UnsafeBufferPointer(start: x, count: 160).contains(where: { $0 != 0 }) {
                            first = i
                        }
                        if first != nil { frame(state, y, x, out.baseAddress! + i) }
                    }
                    // Initial delayed filter output must not overwrite the unprocessed prefix.
                    (out.baseAddress! + delay).update(from: mic.baseAddress!, count: first ?? n)
                }
            }
        }
        return Array(output[delay..<delay+n])
    }
}

private struct SplitAdapter {
    typealias Frame = @convention(c) (OpaquePointer, UnsafePointer<Float>, UnsafePointer<Float>, Int32,
                                    UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) -> Float
    let create: Adapter.Create, destroy: Adapter.Destroy, frame: Frame

    init(_ path: String) throws {
        let library = try #require(dlopen(path, RTLD_NOW | RTLD_LOCAL))
        create = unsafeBitCast(try #require(dlsym(library, "create_split")), to: Adapter.Create.self)
        destroy = unsafeBitCast(try #require(dlsym(library, "destroy_split")), to: Adapter.Destroy.self)
        frame = unsafeBitCast(try #require(dlsym(library, "split_frame")), to: Frame.self)
    }

    func process(_ trial: EchoTrial) -> (strong: [Float], speech: [Float], evidence: [Float]) {
        let n = trial.microphone.count
        let state = create()
        defer { destroy(state) }
        let pad = [Float](repeating: 0, count: 480)
        var strong = [Float](repeating: 0, count: n + pad.count), speech = strong, evidence = [Float]()
        var first: Int?
        (trial.microphone + pad).withUnsafeBufferPointer { mic in
            (trial.reference + pad).withUnsafeBufferPointer { ref in
                strong.withUnsafeMutableBufferPointer { a in
                    speech.withUnsafeMutableBufferPointer { b in
                        for i in stride(from: 0, to: n + 224, by: 160) {
                            let x = ref.baseAddress! + i
                            if first == nil, UnsafeBufferPointer(start: x, count: 160).contains(where: { $0 != 0 }) { first = i }
                            let gap = trial.missing?.overlaps(i..<i+160) == true
                            let value = first == nil ? 1 : frame(state, mic.baseAddress! + i, x, gap ? 1 : 0,
                                                                  a.baseAddress! + i, b.baseAddress! + i)
                            evidence.append(value)
                        }
                        (a.baseAddress! + 128).update(from: mic.baseAddress!, count: first ?? n)
                        (b.baseAddress! + 224).update(from: mic.baseAddress!, count: first ?? n)
                    }
                }
            }
        }
        return (Array(strong[128..<128+n]), Array(speech[224..<224+n]), evidence)
    }
}

private struct Evidence {
    let before: Float, after: Float
    let microphone: Float, echo: Float, residual: Float, reference: Float

    // Reject only strong, sustained attenuation with evidence of playback and raw speech.
    // A surviving speech chunk with appreciable independent energy vetoes rejection.
    static func score(_ chunks: ArraySlice<Self>) -> Float {
        var input: Float = 0, left: Float = 0, explained: Float = 0
        guard chunks.contains(where: { $0.reference > 0.001 }), chunks.contains(where: { $0.before >= 0.5 }) else { return 1 }
        for c in chunks {
            if c.after >= 0.5, c.residual > 0.002, c.residual > 0.15 * c.microphone { return 1 }
            input += c.microphone; left += c.residual; explained += c.echo
        }
        guard explained > input * 0.6 else { return 1 }
        return left / max(input, 1e-8)
    }
}

struct EchoEvidenceTests {
    @Test func rejectsOnlyExplainedFragments() {
        let fragment = Evidence(before: 0.99, after: 0.6, microphone: 1, echo: 0.95, residual: 0.01, reference: 1)
        let independent = Evidence(before: 0.8, after: 0.8, microphone: 0.01, echo: 0, residual: 0.01, reference: 0)
        let missing = Evidence(before: 0.99, after: 0.6, microphone: 1, echo: 0.95, residual: 0.01, reference: 0)
        #expect(Evidence.score([fragment]) < 0.1)
        #expect(Evidence.score([fragment, independent]) == 1)
        #expect(Evidence.score([missing]) == 1)
    }
}

private struct Result {
    var sentences = [(text: String, score: Float)]()
    var checkCPU = 0.0
}

/// See Tests/EchoBench/README.md. No device, session or model download.
struct EchoBench {
    private func detect(_ audio: [Float], vad: VadManager) async throws -> [Float] {
        var state = await vad.makeStreamState(), scores = [Float]()
        for i in stride(from: 0, through: audio.count - Sentences.chunk, by: Sentences.chunk) {
            let result = try await vad.processStreamingChunk(Array(audio[i..<i+Sentences.chunk]), state: state)
            state = result.state
            scores.append(result.probability)
        }
        return scores
    }

    private func hear(_ trial: EchoTrial, clean: [Float], before: [Float], after: [Float], asr: Parakeet) async throws -> Result {
        var sentences = Sentences(), evidence = [Evidence](), result = Result()
        for k in after.indices {
            let i = trial.start + k * Sentences.chunk
            let range = i..<i+Sentences.chunk
            let chunk = Array(clean[range])
            let start = clock()
            let mic = Array(trial.microphone[range])
            evidence.append(Evidence(before: before[k], after: after[k], microphone: vDSP.sumOfSquares(mic),
                                     echo: vDSP.sumOfSquares(vDSP.subtract(mic, chunk)), residual: vDSP.sumOfSquares(chunk),
                                     reference: vDSP.sumOfSquares(Array(trial.reference[range]))))
            result.checkCPU += Double(clock() - start)
            for event in sentences.feed(chunk, probability: after[k], at: .now) {
                if case let .ended(samples, _, _, _) = event {
                    let now = clock()
                    let score = Evidence.score(evidence.suffix(samples.count / Sentences.chunk))
                    result.checkCPU += Double(clock() - now)
                    let text = try await asr.transcribe(samples, names: nil)
                    if !text.isEmpty { result.sentences.append((text, score)) }
                }
            }
        }
        return result
    }

    private func split(_ trial: EchoTrial, adapter: SplitAdapter, vad: VadManager, asr: Parakeet) async throws {
        let start = clock()
        let signals = adapter.process(trial)
        let dsp = clock() - start
        if !trial.reference.contains(where: { $0 != 0 }) {
            #expect(signals.strong == trial.microphone)
            #expect(signals.speech == trial.microphone)
        }
        let strong = try await detect(Array(signals.strong.dropFirst(trial.start)), vad: vad)
        let now = clock()
        let sensitive = try await detect(Array(signals.speech.dropFirst(trial.start)), vad: vad)
        var extra = clock() - now
        var sentences = Sentences(), votes = [Int](), heard = [[Any]]()
        for k in strong.indices {
            let i = trial.start + k * Sentences.chunk
            let begin = clock()
            let frames = signals.evidence[(i+224)/160..<(i+224+Sentences.chunk)/160]
            let (probability, count) = PlaybackFilter.vote(strong: strong[k], sensitive: sensitive[k], ratios: Array(frames))
            votes.append(count)
            extra += clock() - begin
            let chunk = Array(signals.speech[i..<i+Sentences.chunk])
            for event in sentences.feed(chunk, probability: probability, at: .now) {
                if case let .ended(samples, _, _, _) = event {
                    let count = votes.suffix(samples.count / Sentences.chunk).reduce(0, +)
                    let text = try await asr.transcribe(samples, names: nil)
                    if !text.isEmpty { heard.append([text, count]) }
                }
            }
        }
        let row: [Any] = [trial.index, trial.name, "split", trial.expected, trial.microphone.count,
                          trial.microphone.count - trial.start, Double(dsp) / Double(CLOCKS_PER_SEC),
                          Double(extra) / Double(CLOCKS_PER_SEC), heard]
        print("ECHO", String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self))
    }

    private func score(_ trial: EchoTrial, filtered: Bool, vad: VadManager, asr: Parakeet) async throws {
        var audio = PlaybackFilter.Audio(detector: trial.microphone, transcription: trial.microphone)
        if filtered {
            let filter = PlaybackFilter()
            audio = filter.process(microphone: trial.microphone, reference: trial.reference)
            audio.append(filter.finish())
        }
        _ = audio.take(trial.start)
        var detector = await SplitDetector(vad), sentences = Sentences(), heard = [[Any]]()
        if filtered {
            audio.microphone = Array(trial.microphone.dropFirst(trial.start))
            audio.render = Array(trial.reference.dropFirst(trial.start))
        }
        while audio.detector.count >= Sentences.chunk {
            let (strong, speech, ratios) = audio.take(Sentences.chunk)
            let p = try await detector.detect(strong, speech, ratios, speaking: sentences.speaking)
            for event in sentences.feed(speech, probability: p, at: .now) {
                if case let .ended(samples, _, _, _) = event {
                    let text = try await asr.transcribe(samples, names: nil)
                    heard.append([text, detector.keep, detector.votes])
                }
            }
        }
        let row: [Any] = [trial.index, trial.name, filtered ? "split" : "raw", trial.expected, heard]
        print("SHORT", String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self))
    }

    private func homemade(_ trial: EchoTrial) -> [Float] {
        var echo = Echo(), clean = [Float]()
        for j in stride(from: 0, to: trial.microphone.count, by: 1024) {
            let batch = j..<j+1024
            clean += echo.clean(Array(trial.microphone[batch]), playback: Array(trial.reference[batch]))
        }
        return clean
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WRANGLE_ECHO_BENCH"] == "1"))
    func files() async throws {
        let env = ProcessInfo.processInfo.environment
        let tune = env["ECHO_SET"] == "tune"
        var filters = [(String, (EchoTrial) -> [Float])]()
        let splitAdapter = try env["ECHO_SPLIT"].map { try SplitAdapter($0) }
        if splitAdapter == nil { filters.append(("home", homemade)) }
        if let folder = env["ECHO_LIBS"], splitAdapter == nil {
            for (name, delay) in [("aec3", 128), ("speex", 160)] {
                let adapter = try Adapter("\(folder)/\(name).dylib", delay: delay)
                filters.append((name, adapter.clean))
            }
        }
        try #require(AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .ultra), version: .ultra))
        let asr = try await Parakeet.load(names: nil) { _ in }
        let directory = AsrModels.defaultCacheDirectory(for: .ultra).deletingLastPathComponent()
        let model = directory.appending(path: "silero-vad/\(ModelNames.VAD.sileroVadFile)")
        let config = MLModelConfiguration()
        config.computeUnits = VadConfig.default.computeUnits
        let vad = VadManager(vadModel: try MLModel(contentsOf: model, configuration: config))
        if env["ECHO_SET"] == "short" {
            let fixtures = EchoFixtures()
            for second in [false, true] {
                try await fixtures.generate(tune: false, second: second) { trial in
                    guard ["warm", "cold"].contains(trial.name) else { return }
                    print("HELD", second ? 2 : 1)
                    try await score(trial, filtered: true, vad: vad, asr: asr)
                }
            }
            try await fixtures.shortWords { trial in
                for filtered in [false, true] { try await score(trial, filtered: filtered, vad: vad, asr: asr) }
            }
            return
        }
        let second = env["ECHO_SET"] == "second"
        let baseline = try second ? env["ECHO_SPLIT"].map { try Adapter($0, delay: 128) } : nil
        if let baseline { filters.append(("aec3", baseline.clean)) }
        try await EchoFixtures().generate(tune: tune, expanded: splitAdapter != nil, second: second) { trial in
            if let splitAdapter {
                try await split(trial, adapter: splitAdapter, vad: vad, asr: asr)
                if !second { return }
            }
            let raw = Array(trial.microphone.dropFirst(trial.start))
            let now = clock()
            let before = try await detect(raw, vad: vad)
            let vadCPU = Double(clock() - now)
            for (name, filter) in [("raw", { (t: EchoTrial) in t.microphone })] + filters {
                let start = clock()
                let clean = filter(trial)
                let cpu = Double(clock() - start)
                if trial.name == "alone" { #expect(trial.microphone == clean) }
                let after = name == "raw" ? before : try await detect(Array(clean.dropFirst(trial.start)), vad: vad)
                let result = try await hear(trial, clean: clean, before: before, after: after, asr: asr)
                let row: [Any] = [trial.index, trial.name, name, trial.expected, trial.microphone.count, raw.count,
                                  cpu / Double(CLOCKS_PER_SEC), (vadCPU + result.checkCPU) / Double(CLOCKS_PER_SEC),
                                  result.sentences.map { [$0.text, $0.score] as [Any] }]
                let json = try JSONSerialization.data(withJSONObject: row)
                print("ECHO", String(decoding: json, as: UTF8.self))
            }
        }
    }
}
