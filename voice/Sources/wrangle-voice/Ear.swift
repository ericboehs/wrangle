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

    /// The microphone in use changed or went silent: what was being said is lost, and another is being opened.
    var lost: () -> Void = {}
    /// Sound arrives, from a microphone just taken into use. Whether through voice processing: without it a spoken
    /// yes is never accepted. Called again when voice processing comes on late.
    var opened: (_ processed: Bool) -> Void = { _ in }
    /// No question is up, so the microphone in use may be changed for one with voice processing.
    var settled: () -> Bool = { false }

    /// While another app has the microphone: sound is dropped before the voice detector, so nothing of a call is
    /// transcribed, shown or kept, and what was half heard goes too. Opening or closing the microphone leaves it
    /// alone, as a call may already be on: only the session clears it.
    var muted = false {
        didSet { if muted, !oldValue { forget() } }
    }

    private typealias Kind = Microphone.Opening.Kind

    /// A microphone being opened, or open.
    private final class Slot {
        let mic: Mic
        var state = Microphone.Opening.State.opening(since: .now)
        var problem: Error?
        /// Something about it changed and it is being looked at; and changed once more since.
        var checking = false, again = false
        var restarts = 0
        init(_ mic: Mic) { self.mic = mic }
    }

    private var slots = [Kind: Slot]()
    /// The one that is listened to.
    private var using: Kind?
    /// Its number: sound from any other is dropped. Zero is the test build's files.
    private var current: Int?
    private var made = 0
    private var opening = Microphone.Opening()
    /// Sound has come in this session.
    private var sounded = false
    private var asking, watching: Task<Void, Never>?
    private var health = Microphone.Health()
    private var source: AsyncStream<Mic.Chunk>.Continuation?
    private var listening: Task<Void, Never>?
    private var transcribing: Task<Void, Never>?
    private var guessing: Task<Void, Never>?
    /// The voice detector hears speech.
    private var speaking = false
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

    /// Opens the microphone, off the main thread: `opened` says when it hears, `failed` that it cannot. With voice
    /// processing, so the Mac's own sound is taken out of it; when that is slow, without it until it is there.
    func microphone() {
        let source = begin()
        asking = Task { [weak self] in
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            // Stopped, or started anew, while macOS asked.
            guard let self, !Task.isCancelled else { return }
            guard allowed else { return fail("Allow Microphone access for Wrangle Voice.") }
            // The last session's trouble must not cost this one its voice processing.
            health = Microphone.Health()
            opening = Microphone.Opening()
            sounded = false
            watching = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    watch(source)
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }
    }

    /// Ten times a second: whether the microphone in use still hears, and what to open, use or close next.
    private func watch(_ source: AsyncStream<Mic.Chunk>.Continuation) {
        if let using, let slot = slots[using], !slot.checking, health.silent(last: slot.mic.beat.last) { return renew() }
        switch opening.step(processed: state(.processed), plain: state(.plain), using: using,
                            settled: !speaking && waiting == 0 && settled()) {
        case nil: break
        case let .open(kind): open(kind, source)
        case let .use(kind): use(kind)
        case let .close(kind): close(kind)
        case .again:
            // Never heard a thing, and macOS said why: trying again would only hide it.
            if !sounded, let problem = slots[.plain]?.problem { return fail(problem.localizedDescription) }
            renew()
        }
    }

    private func state(_ kind: Kind) -> Microphone.Opening.State {
        guard let slot = slots[kind] else { return .none }
        if case .silent = slot.state, !slot.checking, slot.mic.beat.steady() { return .sounding }
        return slot.state
    }

    private func open(_ kind: Kind, _ source: AsyncStream<Mic.Chunk>.Continuation) {
        made += 1
        let slot = Slot(Mic(id: made, voiceProcessing: kind == .processed, source: source, level: { [weak self] id, value in
            guard let self, id == current else { return }
            level(value)
        }, changed: { [weak self] id in self?.changed(id) }))
        slots[kind] = slot
        settle(kind, slot) { try await slot.mic.open() }
    }

    /// Notes how opening it, or starting it again, went.
    private func settle(_ kind: Kind, _ slot: Slot, _ start: @escaping @MainActor () async throws -> Void) {
        slot.state = .opening(since: .now)
        Task { [weak self] in
            var problem: Error?
            do { try await start() } catch { problem = error }
            guard let self, slots[kind] === slot else { return }
            slot.problem = problem
            slot.state = problem == nil ? .silent(since: .now) : .failed
        }
    }

    private func use(_ kind: Kind) {
        guard let slot = slots[kind] else { return }
        // Nothing half heard through one microphone is joined to what another hears.
        forget()
        using = kind
        current = slot.mic.id
        sounded = true
        health.started()
        opened(kind == .processed)
    }

    private func close(_ kind: Kind) {
        slots.removeValue(forKey: kind)?.mic.close()
        if using == kind { using = nil; current = nil }
    }

    /// The microphone in use is no longer listened to.
    private func lose() {
        guard using != nil else { return }
        using = nil
        current = nil
        forget()
        lost()
    }

    /// Closes what does not hear and opens what there is now, a few times if it is not ready yet.
    private func renew() {
        // Voice processing still on its way is not begun all over because the microphone filling in for it stopped.
        let keeps = using == .plain && slots[.processed].map { !Microphone.Opening.hopeless($0.state) } == true
        lose()
        close(.plain)
        if !keeps { close(.processed) }
        guard health.reopen() else {
            return fail("The microphone stopped working. Check the input device, then start again.")
        }
        guard !keeps else { return }
        // Devices come and go in several steps. Voice processing that keeps stopping the engine is given up for this
        // session, and spoken yes with it.
        opening = Microphone.Opening(began: .now + .milliseconds(500), voiceProcessing: !health.struggling)
    }

    private func fail(_ message: String) {
        stop()
        failed(message)
    }

    /// macOS changed something about an engine: headphones came or went, or voice processing has just set itself up.
    /// Looked at once things have settled; one that still runs as it was made is kept, with what is being said.
    private func changed(_ id: Int) {
        guard let (kind, slot) = slots.first(where: { $0.value.mic.id == id }) else { return }
        if kind == using { health.settling(last: slot.mic.beat.last) }
        slot.again = true
        guard !slot.checking else { return }
        slot.checking = true
        Task { [weak self] in
            var seen = (running: false, unchanged: false, sameDevices: false)
            while slot.again {
                slot.again = false
                try? await Task.sleep(for: .milliseconds(300))
                seen = await slot.mic.look()
            }
            slot.checking = false
            guard let self, slots[kind] === slot else { return }
            if case .failed = slot.state { return }
            switch Microphone.afterChange(running: seen.running, unchanged: seen.unchanged,
                                          sameDevices: seen.sameDevices, restarts: slot.restarts) {
            case .keep: break
            case .restart:
                slot.restarts += 1
                if kind == using {
                    lose()
                    opening.again()
                }
                settle(kind, slot) { try await slot.mic.restart() }
            case .reopen:
                // One that only waited to take over goes; the one in use stays.
                if using != nil, using != kind { close(kind) } else { renew() }
            }
        }
    }

    #if WRANGLE_VOICE_TEST
    /// Feeds files in place of the microphone, in real time, with the waits between them.
    func files(_ feed: [Feed], audio: [String: [Float]], state: @escaping @MainActor () -> Session) {
        let source = begin()
        current = 0
        feeding = Task {
            let step = Duration.seconds(Double(Sentences.chunk) / Double(Sentences.rate))
            let quiet = [Float](repeating: 0, count: Sentences.chunk)
            func push(_ chunk: [Float]) async -> Bool {
                source.yield((chunk, .now, 0))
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
        speaking = false
    }

    /// Closes the microphone and drops anything half heard or not yet transcribed.
    func stop() {
        forget()
        listening?.cancel(); asking?.cancel(); watching?.cancel()
        listening = nil; asking = nil; watching = nil
        #if WRANGLE_VOICE_TEST
        feeding?.cancel(); feeding = nil
        #endif
        source?.finish(); source = nil
        // Also one still opening: it is closed as soon as macOS lets go of it, and nothing it hears is kept.
        close(.processed); close(.plain)
        current = nil
    }

    private func begin() -> AsyncStream<Mic.Chunk>.Continuation {
        stop()
        Self.warm()
        let (stream, source) = AsyncStream.makeStream(of: Mic.Chunk.self, bufferingPolicy: .bufferingNewest(16_000 * 70 / 1024))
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
            for await (samples, at, mic) in stream {
                guard let self, !Task.isCancelled else { return }
                // From a microphone not yet, or no longer, in use.
                guard mic == current else { continue }
                // After a mute, a new microphone or a gap in the sound, nothing from before is joined to what comes.
                let gap = at - (pendingAt + .seconds(Double(pending.count) / Double(Sentences.rate)))
                if generation != self.generation || gap > .seconds(1) {
                    if sentences.speaking, generation == self.generation { self.lostSentence() }
                    self.speaking = false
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
                            self.speaking = true
                            self.started()
                        case let .ended(samples, started, speech, ended):
                            self.speaking = false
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
