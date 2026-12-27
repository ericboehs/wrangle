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

struct Noise {
    var seed: UInt64 = 123
    mutating func next() -> Float {
        seed = seed &* 6364136223846793005 &+ 1
        return Float(seed >> 40) / 8388608 - 1
    }
}

struct EchoFixtures {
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
    private func room(_ ref: [Float], trial: Int, modern: Bool = false, tune: Bool = false, jump: Int? = nil) -> [Float] {
        var random = Noise(seed: UInt64(trial + (tune ? 200 : 92)))
        let delay = 320 + trial * (modern ? 4480 : 2880) / 19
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
            let step = i >= (jump ?? ref.count) ? (delay > 4000 ? -800 : 800) : 0
            let position = Double(i) * (1 + drift) - Double(delay + step)
            guard position >= 0 else { return 0 }
            let j = Int(position), f = Float(position - Double(j))
            return gain * (out[j] + f * (out[j + 1] - out[j]))
        }
    }

    // Calibration and test are separate invocations, including different room seeds.
    func generate(tune: Bool, run: (EchoTrial) async throws -> Void) async throws {
        let prompts = tune ? ["Please bring up my appointments", "Look for a recipe for soup",
                              "Remove this from my shopping list", "Call the office this afternoon"] : commands
        let script = tune ? ["A lighthouse stood on the rocky cliffs above the harbour",
                             "A pair of dogs were sleeping beside the old stove",
                             "Farmers need plenty of sunshine during the summer months",
                             "Fresh bread is available at the bakery every morning"] : stories
        let users = tune ? ["Moira"] : ["Samantha", "Rishi"]
        let hosts = tune ? ["Tessa"] : ["Daniel", "Karen"]
        var clips = [[Float]]()
        for i in script.indices { clips.append(try speech(script[i], voice: hosts[(i / 2) % hosts.count])) }
        for i in prompts.indices {
            let user = try speech(prompts[i], voice: users[i % users.count])
            let video = clips[i], music = instrumental(i, length: video.count)
            if !tune {
                let oldUser = i % 2 == 0 ? user : try speech(commands[i], voice: "Samantha")
                let oldVideo = i / 2 % 2 == 0 ? video : try speech(stories[i], voice: "Daniel")
                let oldMusic = instrumental(i, length: oldVideo.count)
                let n = ((max(oldUser.count + 6400, oldVideo.count) + 32000) / 4096 + 1) * 4096
                let silence = [Float](repeating: 0, count: n)
                var random = Noise(seed: UInt64(i + 7))
                let noise = silence.map { _ in 0.0004 * random.next() }
                for (c, name) in ["oldVideo", "oldMusic", "alone", "oldTalk", "oldSong"].enumerated() {
                    var ref = silence, mic = noise
                    if c != 2 {
                        ref.replaceSubrange(0..<oldVideo.count, with: c == 0 || c == 3 ? oldVideo : oldMusic)
                        mic = vDSP.add(mic, room(ref, trial: i))
                    }
                    if c >= 2 { for j in oldUser.indices { mic[j + 6400] += oldUser[j] } }
                    try await run(EchoTrial(i, name, mic, ref, c >= 2 ? prompts[i] : ""))
                }
            }
            let bed = vDSP.add(video, vDSP.multiply(0.6, music))
            var stream = [Float](), index = i + 1
            while stream.count < 480000 {
                stream += clips[index % clips.count] + [Float](repeating: 0, count: 1600)
                index += 1
            }
            let cases = ["cold", "warm", "bed", "jump", "gap", "stop", "quiet", "equal", "loud"]
                + (i < 2 ? ["stream"] : [])
            for name in cases {
                let start = name == "cold" || name == "stream" ? 0 : 160000
                let play = name == "stream" ? Array(stream.prefix(480000)) : name == "bed" ? bed : video
                let talk = ["quiet", "equal", "loud", "stop"].contains(name)
                let onset = start + (name == "stop" ? play.count : 6400)
                let n = (max(start + play.count, onset + user.count) / 4096 + 9) * 4096
                var ref = Array(stream.prefix(start)) + play
                ref += [Float](repeating: 0, count: n - ref.count)
                let mid = start + play.count / 2
                let path = room(ref, trial: tune ? [2, 8, 13, 17][i] : i, modern: true, tune: tune,
                                jump: name == "jump" || name == "stream" ? mid : nil)
                if name == "gap" || name == "stream" {
                    let gap = name == "stream" ? 320000 : mid
                    ref.replaceSubrange(gap..<gap+3200, with: repeatElement(Float.zero, count: 3200))
                }
                var random = Noise(seed: UInt64(i + 301))
                var mic = path.map { $0 + 0.0004 * random.next() }
                if talk {
                    let db: Float = name == "quiet" ? -10 : name == "loud" ? 10 : 0
                    let rms = vDSP.rootMeanSquare(Array(path[start..<start+play.count]))
                    let gain = name == "stop" ? 1 : rms * pow(10, db / 20) / vDSP.rootMeanSquare(user)
                    for j in user.indices { mic[onset + j] += user[j] * gain }
                }
                try await run(EchoTrial(i, name, mic, ref, talk ? prompts[i] : "", start))
            }
        }
    }
}
