import Accelerate
import CoreML
import FluidAudio
import Foundation
import Testing
import VoiceCore
@testable import wrangle_voice

struct EchoTrial {
    let index: Int, name: String, microphone: [Float], reference: [Float], expected: String, start: Int

    init(_ i: Int, _ name: String, _ mic: [Float], _ ref: [Float], _ expected: String, _ start: Int = 0) {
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
        filters.append(("home", homemade))
        if let folder = env["ECHO_LIBS"] {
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
        try await EchoFixtures().generate(tune: tune) { trial in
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
