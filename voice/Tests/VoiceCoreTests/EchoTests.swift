import Accelerate
import AVFoundation
import CoreML
import FluidAudio
import Testing
import VoiceCore
@testable import wrangle_voice

struct EchoTests {
    @Test func matchesDelay() {
        var echo = Echo()
        var random = Noise()
        let ref = (0..<4096).map { _ in random.next() }
        let mic = [Float](repeating: 0, count: 3200) + ref.prefix(896)
        let output = echo.clean(Array(mic), playback: ref)
        #expect(echo.delay == 3200)
        #expect(vDSP.maximumMagnitude(output) == 0)
    }

    @Test func noPlayback() {
        var echo = Echo()
        let user = (0..<1024).map { sin(Float($0)) }
        #expect(echo.clean(user, playback: user.map { _ in 0 }) == user)
    }
}

private struct Noise {
    var seed: UInt64 = 123
    mutating func next() -> Float {
        seed = seed &* 6364136223846793005 &+ 1
        return Float(seed >> 40) / 8388608 - 1
    }
}

/// WRANGLE_ECHO_BENCH=1 nice swift test -c release -j 3 --filter EchoBench
/// No audio device, no session and no model download. Each trial starts with a cold path.
struct EchoBench {
    private let commands = [
        "Open the calendar for next week", "Show me the latest changes", "Close the window on the left",
        "What is the weather tomorrow", "Search for the train schedule", "Start a new conversation",
        "Move the notes into a folder", "Read the first paragraph", "Save a copy on the desktop",
        "Check the spelling of this word", "Turn the page to the right", "Find my notes from last month",
        "Can you make the text bigger", "Go back to the previous page", "Tell me about this picture",
        "Which files have been changed", "Put this in a new document", "Switch to the other tab",
        "Show the list of open windows", "Write a short summary of this article"
    ]
    private let stories = [
        "On the far side of the valley the sun was rising", "Our next guest has a very interesting story",
        "A new bridge will open to the public this weekend", "These birds travel thousands of miles every year",
        "The final game went into extra time last night", "Add a little water and bring the mixture to a boil",
        "The library has been here for over a century", "Here is a closer look at the engine inside",
        "Everyone agreed it was time to make a change", "The forest is home to many different animals",
        "After the break we will meet the other players", "The trail leads down to a beautiful sandy beach",
        "A cold front is moving in from the north", "This is how the pieces fit together at the top",
        "Our journey begins in a small town by the sea", "Look carefully at the marks along the edge",
        "You can see the mountains from the kitchen window", "There are several ways to solve this problem",
        "The team has been working on this for years", "Thank you for joining us on the program today"
    ]

    private func speech(_ text: String, voice: String) throws -> [Float] {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let say = Process()
        say.executableURL = URL(filePath: "/usr/bin/say")
        say.arguments = ["-o", url.path, "--data-format=LEI16@16000", "-v", voice, text]
        try say.run(); say.waitUntilExit()
        try #require(say.terminationStatus == 0)
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return normalized(Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))))
    }

    private func normalized(_ samples: [Float]) -> [Float] {
        vDSP.multiply(0.04 / vDSP.rootMeanSquare(samples), samples)
    }

    private func instrumental(_ trial: Int, length: Int) -> [Float] {
        var random = Noise(seed: UInt64(trial + 1))
        var audio = [Float]()
        let beat = 3400 + 79 * trial
        for i in 0..<length {
            let t = Float(i % beat) / 16000
            let pitch = Float([0, 7, 3, 10, 5, 12, 8][(i / beat + trial) % 7] + trial % 6)
            let phase = 2 * Float.pi * 165 * pow(2, pitch / 12) * t
            let pluck = (sin(phase) + 0.45 * sin(phase * 2) + 0.2 * sin(phase * 3)) * exp(-10 * t)
            let drum = i / beat % 2 == 0 ? sin(400 * t) : random.next()
            audio.append(pluck + drum * exp(-35 * t))
        }
        return normalized(audio)
    }

    // Direct path, three early reflections and a diffuse tail, soft clipping, fractional
    // resampling in both directions, independent room noise. Vary path and level separately.
    private func room(_ ref: [Float], trial: Int) -> [Float] {
        var random = Noise(seed: UInt64(trial + 92))
        let delay = 320 + trial * 2880 / 19
        let drift = Double(50 + trial * 50 / 19) * (trial.isMultiple(of: 2) ? 1e-6 : -1e-6)
        let gain = pow(Float(10), -Float((trial * 7) % 20) / 19)
        let speaker = ref.map { tanh(4 * $0) / 4 }
        var taps: [(Int, Float)] = [(0, 1), (65 + trial, 0.34), (181 - trial, -0.23), (350, 0.15)]
        for i in 1...100 { taps.append((360 + 35 * i, random.next() * 0.075 * exp(-Float(i) / 25))) }
        var out = ref.map { _ in Float.zero }
        for (lag, level) in taps {
            for i in lag..<ref.count { out[i] += level * speaker[i - lag] }
        }
        return ref.indices.map { i in
            let position = Double(i) * (1 + drift) - Double(delay)
            guard position >= 0 else { return 0 }
            let j = Int(position), f = Float(position - Double(j))
            return gain * (out[j] + f * (out[j + 1] - out[j]))
        }
    }

    private func hear(_ audio: [Float], vad: VadManager, asr: Parakeet) async throws -> [String] {
        var state = await vad.makeStreamState(), sentences = Sentences(), results = [String]()
        for i in stride(from: 0, through: audio.count - Sentences.chunk, by: Sentences.chunk) {
            let chunk = Array(audio[i..<(i + Sentences.chunk)])
            let result = try await vad.processStreamingChunk(chunk, state: state)
            state = result.state
            for event in sentences.feed(chunk, probability: result.probability, at: .now) {
                if case let .ended(samples, _, _, _) = event {
                    let text = try await asr.transcribe(samples, names: nil)
                    if !text.isEmpty { results.append(text) }
                }
            }
        }
        return results
    }

    private func words(_ text: String) -> [Substring] { text.lowercased().split { !$0.isLetter } }

    private func errors(_ expected: String, _ heard: [String]) -> Int {
        let source = words(expected)
        var row = Array(0...source.count)
        for word in words(heard.joined(separator: " ")) {
            var next = [row[0] + 1]
            for (i, token) in source.enumerated() {
                next.append(min(row[i + 1] + 1, next[i] + 1, row[i] + (token == word ? 0 : 1)))
            }
            row = next
        }
        return row.last!
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WRANGLE_ECHO_BENCH"] == "1"))
    func files() async throws {
        try #require(AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .ultra), version: .ultra))
        let asr = try await Parakeet.load(names: nil) { _ in }
        let directory = AsrModels.defaultCacheDirectory(for: .ultra).deletingLastPathComponent()
        let model = directory.appending(path: "silero-vad/\(ModelNames.VAD.sileroVadFile)")
        let config = MLModelConfiguration()
        config.computeUnits = VadConfig.default.computeUnits
        let vad = VadManager(vadModel: try MLModel(contentsOf: model, configuration: config))
        var totals = Array(repeating: [0, 0], count: 5)
        var times = Array(repeating: [Double](), count: 5)
        var cpu = Array(repeating: 0.0, count: 5)
        for i in commands.indices {
            let user = try speech(commands[i], voice: "Samantha")
            let video = try speech(stories[i], voice: "Daniel")
            let music = instrumental(i, length: video.count)
            let n = ((max(user.count + 6400, video.count) + 32000) / 4096 + 1) * 4096
            let silence = [Float](repeating: 0, count: n)
            var random = Noise(seed: UInt64(i + 7))
            let noise = silence.map { _ in 0.0004 * random.next() }
            for c in 0..<5 {
                var ref = silence, mic = noise
                if c != 2 {
                    ref.replaceSubrange(0..<video.count, with: c == 0 || c == 3 ? video : music)
                    mic = vDSP.add(mic, room(ref, trial: i))
                }
                if c >= 2 { for j in user.indices { mic[j + 6400] += user[j] } }
                var echo = Echo(), clean = [Float]()
                let start = clock()
                for j in stride(from: 0, to: n, by: 1024) {
                    let batch = j..<(j + 1024)
                    let now = DispatchTime.now().uptimeNanoseconds
                    clean += echo.clean(Array(mic[batch]), playback: Array(ref[batch]))
                    times[c].append(Double(DispatchTime.now().uptimeNanoseconds - now) / 1e6)
                }
                cpu[c] += Double(clock() - start) / Double(CLOCKS_PER_SEC)
                if c == 2 { #expect(mic == clean) }
                for (k, audio) in [mic, clean].enumerated() {
                    let heard = try await hear(audio, vad: vad, asr: asr)
                    totals[c][k] += c < 2 ? heard.count : errors(commands[i], heard)
                    print("trial \(i) case \(c) mode \(k): \(heard)")
                }
            }
        }
        print("Words", commands.map { words($0).count }.reduce(0, +))
        for c in 0..<5 {
            let sorted = times[c].sorted()
            print("Case", c, totals[c], "ms p99/max", sorted[sorted.count * 99 / 100], sorted.last!,
                  "DSP CPU %", 100 * cpu[c] / (Double(sorted.count) * 0.064))
        }
    }
}
