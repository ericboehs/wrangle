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

    /// The microphone changed or went silent: what was being said is lost, and it is opened again.
    var lost: () -> Void = {}
    /// It is open again. Whether voice processing is on: without it a spoken yes is never accepted.
    var reopened: (_ processed: Bool) -> Void = { _ in }

    /// While another app has the microphone: sound is dropped before the voice detector, so nothing of a call is
    /// transcribed, shown or kept, and what was half heard goes too. Opening or closing the microphone leaves it
    /// alone, as a call may already be on: only the session clears it.
    var muted = false {
        didSet { if muted, !oldValue { forget() } }
    }

    private typealias Chunk = (samples: [Float], at: ContinuousClock.Instant)

    private var engine: AVAudioEngine?
    /// What the engine's tap and converter were made for.
    private var format: AVAudioFormat?
    private var processed = false
    private var changes: NSObjectProtocol?
    private var watchdog, reopening, checking: Task<Void, Never>?
    private var health = Microphone.Health()
    private let beat = Microphone.Beat()
    private var source: AsyncStream<Chunk>.Continuation?
    private var listening: Task<Void, Never>?
    private var transcribing: Task<Void, Never>?
    private var guessing: Task<Void, Never>?
    /// Sentences not yet transcribed.
    private var waiting = 0
    /// Bumped on every stop, mute and change of microphone: nothing heard before it is ever delivered.
    private var generation = 0
    #if WRANGLE_VOICE_TEST
    private var feeding: Task<Void, Never>?
    /// Sentences heard so far (with words or not): a feed waits for the last file's to be dealt with.
    private var heardCount = 0
    #endif

    private static var detector: Task<VadManager, Error>?

    /// Loads the voice detector (a small model, downloaded once).
    static func warm() {
        if detector == nil { detector = Task { try await VadManager() } }
    }

    /// Opens the microphone with voice processing, so the Mac's own sound is taken out of it. Returns whether
    /// voice processing is on: without it a spoken yes is never accepted.
    func microphone() async throws -> Bool {
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Problem("Allow Microphone access for Wrangle Voice.") }
        let source = begin()
        // Before opening: the last session's trouble must not cost this one its voice processing.
        health = Microphone.Health()
        let processed = try open(source)
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                if reopening == nil, health.silent(last: beat.last) { reopen() }
            }
        }
        return processed
    }

    /// A fresh engine, tap and converter for whatever the input device is now.
    private func open(_ source: AsyncStream<Chunk>.Continuation) throws -> Bool {
        let (engine, processed) = try Microphone.open { voiceProcessing in
            // Voice processing that keeps stopping the engine is given up, and spoken yes with it.
            if voiceProcessing, health.struggling { throw Problem("Voice processing keeps stopping the microphone.") }
            return try engine(source, voiceProcessing: voiceProcessing)
        }
        self.engine = engine
        self.processed = processed
        health.started()
        // Posted on a thread of its own, and the engine must not be let go from inside it.
        changes = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                         queue: nil) { [weak self] _ in
            Task { @MainActor in self?.changed() }
        }
        return processed
    }

    private func engine(_ source: AsyncStream<Chunk>.Continuation, voiceProcessing: Bool) throws
        -> (AVAudioEngine, processed: Bool) {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if voiceProcessing {
            try input.setVoiceProcessingEnabled(true)
            // Other apps' sound stays as loud as it can.
            input.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let native = input.outputFormat(forBus: 0)
        guard native.sampleRate > 0, native.channelCount > 0,
              let single = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: native.sampleRate, channels: 1,
                                         interleaved: false),
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: single, to: mono) else { throw Problem("No usable microphone.") }
        input.installTap(onBus: 0, bufferSize: 2048, format: native,
                         block: Self.tap(single, converter, source, beat) { @MainActor [weak self] value in self?.level(value) })
        // Voice processing needs the output side running too.
        if voiceProcessing { _ = engine.outputNode }
        format = native
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        return (engine, voiceProcessing && input.isVoiceProcessingEnabled)
    }

    private func close() {
        if let changes { NotificationCenter.default.removeObserver(changes) }
        changes = nil
        guard let engine else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
    }

    /// Headphones came or went, or another device was chosen: macOS has usually stopped the engine. One that still
    /// runs as it was made is kept, with whatever is being said, and looked at once more when things have settled;
    /// if its sound stops, the watchdog sees to it.
    private func changed() {
        guard engine != nil, reopening == nil else { return }
        health.settling(last: beat.last)
        guard fine else { return reopen() }
        guard checking == nil else { return }
        checking = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled else { return }
            checking = nil
            if engine != nil, reopening == nil, !fine { reopen() }
        }
    }

    private var fine: Bool {
        guard let engine else { return false }
        let input = engine.inputNode
        return health.keeps(running: engine.isRunning,
                            unchanged: input.outputFormat(forBus: 0) == format && input.isVoiceProcessingEnabled == processed,
                            last: beat.last)
    }

    /// Closes the microphone and opens what there is now, a few times if it is not ready yet.
    private func reopen() {
        guard let source else { return }
        forget()
        lost()
        reopening = Task { [weak self] in
            // Devices come and go in several steps.
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                if fine {
                    reopening = nil
                    reopened(processed)
                    return
                }
                close()
                guard health.reopen() else {
                    reopening = nil
                    failed("The microphone stopped working. Check the input device, then start again.")
                    return
                }
                guard let processed = try? open(source) else { continue }
                reopening = nil
                reopened(processed)
                return
            }
        }
    }

    #if WRANGLE_VOICE_TEST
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

    #endif

    /// Drops what is half heard or not yet transcribed.
    private func forget() {
        generation += 1
        transcribing?.cancel(); guessing?.cancel()
        transcribing = nil; guessing = nil
        waiting = 0
    }

    /// Closes the microphone and drops anything half heard or not yet transcribed.
    func stop() {
        forget()
        listening?.cancel(); watchdog?.cancel(); reopening?.cancel(); checking?.cancel()
        listening = nil; watchdog = nil; reopening = nil; checking = nil
        #if WRANGLE_VOICE_TEST
        feeding?.cancel(); feeding = nil
        #endif
        source?.finish(); source = nil
        close()
    }

    private func begin() -> AsyncStream<Chunk>.Continuation {
        stop()
        Self.warm()
        let (stream, source) = AsyncStream.makeStream(of: Chunk.self, bufferingPolicy: .bufferingNewest(16_000 * 70 / 1024))
        self.source = source
        listening = Task { [weak self] in
            let vad: VadManager
            do {
                guard let loaded = try await Ear.detector?.value else { return }
                vad = loaded
            } catch {
                guard !Task.isCancelled else { return }
                self?.failed("The voice detector could not load: \(error.localizedDescription)")
                return
            }
            var state = await vad.makeStreamState()
            var sentences = Sentences()
            var pending = [Float]()
            var pendingAt = ContinuousClock.now
            var lastGuess = ContinuousClock.now
            var generation = self?.generation
            for await (samples, at) in stream {
                guard let self, !Task.isCancelled else { return }
                // After a mute, a new microphone or a gap in the sound, nothing from before is joined to what comes.
                let gap = at - (pendingAt + .seconds(Double(pending.count) / Double(Sentences.rate)))
                if generation != self.generation || gap > .seconds(1) {
                    if sentences.speaking, generation == self.generation { self.lostSentence() }
                    generation = self.generation
                    pending = []
                    sentences.reset()
                    state = await vad.makeStreamState()
                }
                if self.muted { pendingAt = at; continue }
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
                    // Muted, stopped or reopened while the detector ran.
                    guard generation == self.generation, !Task.isCancelled else { break }
                    for event in sentences.feed(chunk, probability: result.probability, at: chunkAt) {
                        switch event {
                        case .started:
                            lastGuess = .now
                            self.started()
                        case let .ended(samples, started, speech, ended):
                            self.transcribe(samples) { Heard($0, started: started, speech: speech, ended: ended) }
                        }
                    }
                    if sentences.speaking, ContinuousClock.now - lastGuess > .seconds(1) {
                        lastGuess = .now
                        self.guess(sentences.sofar)
                    }
                }
            }
        }
        return source
    }

    /// A sentence cut off by a gap in the sound: it counts as one with no words.
    private func lostSentence() {
        sentence(Heard("", started: .now, ended: .now))
    }

    /// Sentences are transcribed one after another, so they arrive in the order they were said.
    private func transcribe(_ samples: [Float], _ heard: @escaping (String) -> Heard) {
        guessing?.cancel()
        let previous = transcribing
        let generation = generation
        waiting += 1
        transcribing = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            let text = await Hearing.shared.transcribe(samples)
            guard let self, !Task.isCancelled, self.generation == generation else { return }
            waiting -= 1
            #if WRANGLE_VOICE_TEST
            heardCount += 1
            #endif
            sentence(heard(text))
        }
    }

    /// The live text while someone speaks: Parakeet on what was said so far, at most one guess at a time, and
    /// none while a whole sentence waits for the recognizer.
    private func guess(_ samples: [Float]) {
        guard guessing == nil, waiting == 0 else { return }
        let generation = generation
        guessing = Task { [weak self] in
            defer { if self?.generation == generation { self?.guessing = nil } }
            guard let text = await Hearing.shared.guess(samples), let self, !Task.isCancelled,
                  self.generation == generation, !text.isEmpty else { return }
            partial(text)
        }
    }

    /// Channel one only (voice processing may give several), at 16 kHz, timed by when the hardware captured it.
    nonisolated private static func tap(_ single: AVAudioFormat, _ converter: AVAudioConverter,
                                        _ source: AsyncStream<Chunk>.Continuation, _ beat: Microphone.Beat,
                                        _ level: @escaping @MainActor @Sendable (Float) -> Void) -> AVAudioNodeTapBlock {
        { buffer, when in
            // Without a sure time it could pass for newer than it is, so it is dropped.
            let ago = when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: mach_absolute_time())
                - AVAudioTime.seconds(forHostTime: when.hostTime) : nil
            guard let at = Microphone.captured(ago: ago, now: .now) else { return }
            guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0,
                  let first = AVAudioPCMBuffer(pcmFormat: single, frameCapacity: buffer.frameLength) else { return }
            first.frameLength = buffer.frameLength
            first.floatChannelData?[0].update(from: channel, count: Int(buffer.frameLength))
            let heard = loudness(first)
            Task { @MainActor in level(heard) }
            guard let output = convert(first, converter), let samples = output.floatChannelData else { return }
            beat.beat()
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
