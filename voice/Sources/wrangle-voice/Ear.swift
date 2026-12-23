import AVFoundation
import FluidAudio
import VoiceCore

/// The session's ear: audio from the microphone (or from files, for tests) at 16 kHz mono, cut into sentences by
/// FluidAudio's voice detector and transcribed one at a time, in order.
@MainActor
final class Ear {
    /// Speech began. Called before the sentence is known.
    var started: () -> Void = {}
    /// What has been heard so far in the sentence (only while Parakeet is ready).
    var partial: (String) -> Void = { _ in }
    var sentence: (Heard) -> Void = { _ in }
    var level: (Float) -> Void = { _ in }
    var failed: (String) -> Void = { _ in }

    private var engine: AVAudioEngine?
    private var source: AsyncStream<(samples: [Float], at: ContinuousClock.Instant)>.Continuation?
    private var listening: Task<Void, Never>?
    private var feeding: Task<Void, Never>?
    private var transcribing: Task<Void, Never>?
    private var guessing: Task<Void, Never>?
    /// Bumped on every stop: a sentence from an earlier start is never delivered.
    private var generation = 0
    /// Sentences heard so far (with words or not): a feed waits for the last file's to be dealt with.
    private var heardCount = 0

    private static var detector: Task<VadManager, Error>?

    /// Loads the voice detector (a small model, downloaded once).
    static func warm() {
        if detector == nil { detector = Task { try await VadManager() } }
    }

    /// Opens the microphone with voice processing, so the Mac's own sound is taken out of it. Returns whether
    /// voice processing is on: without it a spoken yes is never accepted.
    func microphone() async throws -> Bool {
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Problem("Allow Microphone access for Wrangle Voice.") }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        var processed = false
        do {
            try input.setVoiceProcessingEnabled(true)
            // Other apps' sound stays as loud as it can.
            input.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
            processed = input.isVoiceProcessingEnabled
        } catch {
            processed = false
        }
        let native = input.outputFormat(forBus: 0)
        guard native.sampleRate > 0, native.channelCount > 0,
              let single = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: native.sampleRate, channels: 1,
                                         interleaved: false),
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: single, to: mono) else { throw Problem("No usable microphone.") }
        let source = begin()
        input.installTap(onBus: 0, bufferSize: 2048, format: native,
                         block: Self.tap(single, converter, source) { @MainActor [weak self] value in self?.level(value) })
        // Voice processing needs the output side running too.
        _ = engine.outputNode
        engine.prepare()
        try engine.start()
        self.engine = engine
        return processed
    }

    /// Feeds files in place of the microphone, in real time, with the waits between them.
    func files(_ feed: [Feed], audio: [String: [Float]], state: @escaping @MainActor () -> Session) {
        let source = begin()
        feeding = Task {
            let step = Duration.seconds(Double(Sentences.chunk) / Double(Sentences.rate))
            let quiet = [Float](repeating: 0, count: Sentences.chunk)
            func push(_ chunk: [Float]) async -> Bool {
                source.yield((chunk, .now))
                try? await Task.sleep(for: step)
                return !Task.isCancelled
            }
            var before: Int?
            for item in feed {
                // What a file said is heard and acted on before any wait starts counting.
                if let before, item == .idle {
                    let until = ContinuousClock.now + .seconds(15)
                    while await MainActor.run(body: { self.heardCount }) == before, .now < until {
                        guard await push(quiet) else { return }
                    }
                }
                before = item.isFile ? await MainActor.run { self.heardCount } : nil
                switch item {
                case let .file(path):
                    let samples = audio[path] ?? []
                    var index = 0
                    while index < samples.count {
                        let end = min(index + Sentences.chunk, samples.count)
                        guard await push(Array(samples[index..<end])) else { return }
                        index = end
                    }
                case let .pause(seconds):
                    let until = ContinuousClock.now + .seconds(seconds)
                    while .now < until { guard await push(quiet) else { return } }
                case .question, .idle, .working:
                    while !Self.reached(item, state()) { guard await push(quiet) else { return } }
                    if item == .question {
                        let until = ContinuousClock.now + .seconds(2)
                        while .now < until { guard await push(quiet) else { return } }
                    }
                }
            }
            // Enough quiet to end the last sentence.
            for _ in 0..<12 { guard await push(quiet) else { return } }
        }
    }

    private static func reached(_ item: Feed, _ session: Session) -> Bool {
        switch item {
        case .question: session.question != nil
        case .idle: session.phase == .listening || !session.active
        case .working: session.phase == .working(.agent) || session.phase == .working(.local)
        default: true
        }
    }

    /// Closes the microphone and drops anything half heard or not yet transcribed.
    func stop() {
        generation += 1
        feeding?.cancel(); listening?.cancel(); transcribing?.cancel(); guessing?.cancel()
        feeding = nil; listening = nil; transcribing = nil; guessing = nil
        source?.finish(); source = nil
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        engine = nil
    }

    private func begin() -> AsyncStream<(samples: [Float], at: ContinuousClock.Instant)>.Continuation {
        stop()
        Self.warm()
        let (stream, source) = AsyncStream.makeStream(of: (samples: [Float], at: ContinuousClock.Instant).self,
                                                      bufferingPolicy: .bufferingNewest(16_000 * 70 / 1024))
        self.source = source
        let generation = generation
        listening = Task { [weak self] in
            let vad: VadManager
            do {
                guard let loaded = try await Ear.detector?.value else { return }
                vad = loaded
            } catch {
                self?.failed("The voice detector could not load: \(error.localizedDescription)")
                return
            }
            var state = await vad.makeStreamState()
            var sentences = Sentences()
            var pending = [Float]()
            var pendingAt = ContinuousClock.now
            var lastGuess = ContinuousClock.now
            for await (samples, at) in stream {
                // Timed by the newest audio: what is left over came just before it.
                pendingAt = at - .seconds(Double(pending.count) / Double(Sentences.rate))
                pending += samples
                while pending.count >= Sentences.chunk {
                    let chunk = Array(pending.prefix(Sentences.chunk))
                    let chunkAt = pendingAt
                    pending.removeFirst(Sentences.chunk)
                    pendingAt = chunkAt + .seconds(Double(Sentences.chunk) / Double(Sentences.rate))
                    guard let result = try? await vad.processStreamingChunk(chunk, state: state) else { continue }
                    state = result.state
                    for event in sentences.feed(chunk, probability: result.probability, at: chunkAt) {
                        guard let self, self.generation == generation else { return }
                        switch event {
                        case .started:
                            lastGuess = .now
                            self.started()
                        case let .ended(samples, started, ended):
                            self.transcribe(samples, started: started, ended: ended, generation: generation)
                        }
                    }
                    if sentences.speaking, ContinuousClock.now - lastGuess > .seconds(1) {
                        lastGuess = .now
                        self?.guess(sentences.sofar, generation: generation)
                    }
                }
            }
        }
        return source
    }

    /// Sentences are transcribed one after another, so they arrive in the order they were said.
    private func transcribe(_ samples: [Float], started: ContinuousClock.Instant, ended: ContinuousClock.Instant,
                            generation: Int) {
        guessing?.cancel()
        let previous = transcribing
        transcribing = Task { [weak self] in
            await previous?.value
            let text = await Hearing.shared.transcribe(samples)
            guard let self, !Task.isCancelled, self.generation == generation else { return }
            self.heardCount += 1
            self.sentence(Heard(text, started: started, ended: ended))
        }
    }

    /// The live text while someone speaks: Parakeet on what was said so far, at most one guess at a time.
    private func guess(_ samples: [Float], generation: Int) {
        guard guessing == nil, transcribing == nil || transcribing?.isCancelled == true else { return }
        guessing = Task { [weak self] in
            defer { if self?.generation == generation { self?.guessing = nil } }
            guard let text = await Hearing.shared.guess(samples), let self, !Task.isCancelled,
                  self.generation == generation, !text.isEmpty else { return }
            self.partial(text)
        }
    }

    /// Channel one only (voice processing may give several), at 16 kHz, timed by when the hardware captured it.
    nonisolated private static func tap(_ single: AVAudioFormat, _ converter: AVAudioConverter,
                                        _ source: AsyncStream<(samples: [Float], at: ContinuousClock.Instant)>.Continuation,
                                        _ level: @escaping @MainActor @Sendable (Float) -> Void) -> AVAudioNodeTapBlock {
        { buffer, when in
            // How long ago the first sample was captured. Late is never early: an unknown time counts as now.
            var at = ContinuousClock.now
            if when.isHostTimeValid {
                let ago = AVAudioTime.seconds(forHostTime: mach_absolute_time())
                    - AVAudioTime.seconds(forHostTime: when.hostTime)
                if ago > 0, ago < 5 { at = at - .seconds(ago) }
            }
            guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0,
                  let first = AVAudioPCMBuffer(pcmFormat: single, frameCapacity: buffer.frameLength) else { return }
            first.frameLength = buffer.frameLength
            first.floatChannelData?[0].update(from: channel, count: Int(buffer.frameLength))
            let heard = loudness(first)
            Task { @MainActor in level(heard) }
            guard let output = convert(first, converter), let samples = output.floatChannelData else { return }
            source.yield((Array(UnsafeBufferPointer(start: samples[0], count: Int(output.frameLength))), at))
        }
    }

    /// The buffer's loudness from 0 (a quiet room) to 1 (speaking up).
    nonisolated private static func loudness(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for index in 0 ..< Int(buffer.frameLength) { sum += samples[index] * samples[index] }
        let decibels = 10 * log10(max(sum / Float(buffer.frameLength), 1e-10))
        return min(max((decibels + 50) / 38, 0), 1)
    }
}

/// Converts one buffer, on the audio thread, before AVAudioEngine reuses it.
func convert(_ buffer: AVAudioPCMBuffer, _ converter: AVAudioConverter) -> AVAudioPCMBuffer? {
    let format = converter.outputFormat
    let frames = ceil(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 16
    guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
    var supplied = false
    let status = converter.convert(to: output, error: nil) { _, state in
        state.pointee = supplied ? .noDataNow : .haveData
        if supplied { return nil }
        supplied = true
        return buffer
    }
    return status != .error && output.frameLength > 0 ? output : nil
}
