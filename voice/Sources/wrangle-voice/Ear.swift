import AVFoundation
import FluidAudio
import VoiceCore

/// A matching partial can advance a reversible opening only. Never shorten the
/// sentence, draft an agent prompt or replace the detector-aligned transcript.
struct OpeningHint {
    var live: String?
    private var pending: (() -> Void)?

    func accepts(_ words: String) -> Bool {
        func normalized(_ text: String) -> String { text.lowercased().replacing(/[.?!]$/, with: "") }
        return live.map(normalized) == normalized(words) && Plan.complete(words)
    }

    mutating func schedule(_ words: String, _ open: @escaping () -> Void) {
        pending = accepts(words) ? open : nil
    }

    mutating func cancel() { pending = nil }

    mutating func check(quiet: Bool) {
        guard quiet, let open = pending else { return }
        cancel()
        open()
    }
}

/// The session's ear: audio from the microphone (or from files, for tests) at 16 kHz mono, cut into sentences by
/// FluidAudio's voice detector and transcribed one at a time, in order.
@MainActor
final class Ear {
    /// Speech began. Called before the sentence is known.
    var started: () -> Void = {}
    /// What has been heard so far in the sentence (only while Parakeet is ready).
    var partial: (String) -> Void = { _ in }
    var wantsGuesses: () -> Bool = { false }
    var dropped: () -> Void = {}
    private var sentences = Sentences()
    private var pauseEnd = ContinuousClock.now
    private var follow: (text: String, end: ContinuousClock.Instant)?
    var sentence: (Heard) async -> Void = { _ in }
    /// The words said before a pause that may be the end. The sentence is not over: only for planning.
    var paused: (String) -> Void = { _ in }
    var hint: (String?) -> Void = { _ in }
    private(set) var scouting: Task<Void, Never>?
    private var onPause: (() -> Void)?
    private var openingHint = OpeningHint()

    func hintedOpening(_ words: String, _ open: @escaping () -> Void) {
        openingHint.schedule(words, open)
    }
    private var ready: (() -> Void)? { didSet { if ready == nil { onPause = nil } } }
    private var checkingChunk = false
    var pauseTrace: (String) -> Void = { _ in }
    /// It was not the end, or what was said is dropped: whatever was planned from those words is void.
    var resumed: () -> Void = {}
    var level: (Float) -> Void = { _ in }
    var failed: (String) -> Void = { _ in }

    /// The microphone in use changed or went silent: what was being said is lost, and another is being opened.
    var lost: () -> Void = {}
    /// Sound arrives, from a microphone just opened.
    var opened: () -> Void = {}

    let playback = Playback()
    /// Do not open the tap until the first check for an existing call finishes.
    var checkedForCall = false {
        didSet { if checkedForCall != oldValue { updatePlayback() } }
    }

    private func updatePlayback() {
        playback.listen(checkedForCall && !muted && current != nil && current != 0)
    }

    /// While another app has the microphone: sound is dropped before the voice detector, so nothing of a call is
    /// transcribed, shown or kept, and what was half heard goes too. Opening or closing the microphone leaves it
    /// alone, as a call may already be on: only the session clears it.
    var muted = false {
        didSet {
            guard muted != oldValue else { return }
            if muted { forget() } else { updatePlayback() }
        }
    }

    /// The microphone being opened, or open.
    private final class Slot {
        let mic: Mic
        var state = Microphone.Opening.State.opening(since: .now)
        var problem: Error?
        /// Something about it changed and it is being looked at; and changed once more since.
        var checking = false, again = false
        init(_ mic: Mic) { self.mic = mic }
    }

    private var slot: Slot?
    /// The number of the microphone that is listened to: sound from any other is dropped. Zero is the test build's
    /// files.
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
    /// The words of the pause that may be the end, by the number of that pause.
    private let early = Ahead<Int, String>()
    private var pauses = 0
    private var pause: Int?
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

    /// The microphone is allowed. Once known, a session starts without asking macOS again.
    private static var allowed = false

    /// At launch: asks for the microphone if macOS has not yet, and gets ready to open it. Opens nothing.
    static func prepare() {
        Task { allowed = await AVCaptureDevice.requestAccess(for: .audio) }
        Mic.warm()
    }

    /// Opens the microphone, off the main thread: `opened` says when it hears, `failed` that it cannot.
    func microphone() {
        let source = begin()
        guard !Self.allowed else { return watch(source) }
        asking = Task { [weak self] in
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            Self.allowed = allowed
            // Stopped, or started anew, while macOS asked.
            guard let self, !Task.isCancelled else { return }
            guard allowed else { return fail("Allow Microphone access for Wrangle Voice.") }
            watch(source)
        }
    }

    private func watch(_ source: AsyncStream<Mic.Chunk>.Continuation) {
        health = Microphone.Health()
        opening = Microphone.Opening()
        sounded = false
        look(source)
        watching = Task { [weak self] in
            while !Task.isCancelled {
                // Often until it hears, so "Listening" shows at once.
                try? await Task.sleep(for: .milliseconds(self?.current == nil ? 20 : 100))
                guard let self, !Task.isCancelled else { return }
                look(source)
            }
        }
    }

    /// Whether the microphone in use still hears, and whether to open or use one next.
    private func look(_ source: AsyncStream<Mic.Chunk>.Continuation) {
        if current != nil, let slot, !slot.checking, health.silent(last: slot.mic.beat.last) { return renew() }
        switch opening.step(state, using: current != nil) {
        case nil: break
        case .open: open(source)
        case .use: use()
        case .again:
            // Never heard a thing, and macOS said why: trying again would only hide it.
            if !sounded, let problem = slot?.problem { return fail(problem.localizedDescription) }
            renew()
        }
    }

    private var state: Microphone.Opening.State {
        guard let slot else { return .none }
        if case .silent = slot.state, !slot.checking, slot.mic.beat.steady() { return .sounding }
        return slot.state
    }

    private func open(_ source: AsyncStream<Mic.Chunk>.Continuation) {
        made += 1
        let slot = Slot(Mic(id: made, source: source, level: { [weak self] id, value in
            guard let self, id == current else { return }
            level(value)
        }, changed: { [weak self] id in self?.changed(id) }))
        self.slot = slot
        Task { [weak self] in
            var problem: Error?
            do { try await slot.mic.open() } catch { problem = error }
            guard let self, self.slot === slot else { return }
            slot.problem = problem
            slot.state = problem == nil ? .silent(since: .now) : .failed
        }
    }

    private func use() {
        guard let slot else { return }
        // Nothing half heard through one microphone is joined to what another hears.
        forget()
        current = slot.mic.id
        updatePlayback()
        sounded = true
        health.started()
        opened()
    }

    /// Closes what does not hear and opens what there is now, a few times if it is not ready yet.
    private func renew() {
        slot?.mic.close()
        slot = nil
        if current != nil {
            current = nil
            forget()
            lost()
        }
        guard health.reopen() else {
            return fail("The microphone stopped working. Check the input device, then start again.")
        }
        // Devices come and go in several steps.
        opening = Microphone.Opening(began: .now + .milliseconds(500))
    }

    private func fail(_ message: String) {
        stop()
        failed(message)
    }

    /// macOS changed something about the input: headphones came or went, or another device was chosen. Looked at once
    /// things have settled; one that still runs as it was opened is kept, with what is being said.
    private func changed(_ id: Int) {
        guard let slot, slot.mic.id == id else { return }
        if current == id { health.settling(last: slot.mic.beat.last) }
        slot.again = true
        guard !slot.checking else { return }
        slot.checking = true
        Task { [weak self] in
            var good = false
            while slot.again {
                slot.again = false
                try? await Task.sleep(for: .milliseconds(300))
                good = await slot.mic.good()
            }
            slot.checking = false
            guard let self, self.slot === slot else { return }
            if case .failed = slot.state { return }
            if !good { renew() }
        }
    }

    #if WRANGLE_VOICE_TEST
    /// Feeds files in place of the microphone, in real time, with the waits between them.
    func files(_ feed: [Feed], audio: [String: [Float]], state: @escaping @MainActor () -> Session) {
        let source = begin()
        current = 0
        feeding = Task {
            let step = Duration.seconds(Double(Sentences.frame) / Double(Sentences.rate))
            let quiet = [Float](repeating: 0, count: Sentences.frame)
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
                        let end = min(index + Sentences.frame, samples.count)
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
            for _ in 0..<(12 * Sentences.chunk / Sentences.frame) { guard await push(quiet) else { return } }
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
        playback.listen(false)
        generation += 1
        dropped()
        follow = nil
        sentences.reset()
        checkingChunk = false
        cancelScout()
        ready = nil
        transcribing?.cancel(); guessing?.cancel()
        transcribing = nil; guessing = nil
        early.drop()
        pause = nil
        resumed()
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
        slot?.mic.close()
        slot = nil
        current = nil
    }

    private func begin() -> AsyncStream<Mic.Chunk>.Continuation {
        stop()
        Self.warm()
        let (stream, source) = AsyncStream.makeStream(of: Mic.Chunk.self, bufferingPolicy: .bufferingNewest(Sentences.rate * 70 / Sentences.frame))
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
            var detector = await SplitDetector(vad)
            self?.sentences.reset()
            var pending = PlaybackFilter.Audio()
            var pendingAt = ContinuousClock.now
            var lastGuess = ContinuousClock.now
            var generation = self?.generation
            for await (samples, at, mic) in stream {
                guard let self, !Task.isCancelled else { return }
                // From a microphone not yet, or no longer, in use.
                guard mic == current else { continue }
                // After a mute, a new microphone or a gap in the sound, nothing from before is joined to what comes.
                let buffered = pending.detector.count + playback.latency
                let gap = at - (pendingAt + .seconds(Double(buffered) / Double(Sentences.rate)))
                if generation != self.generation || gap > .seconds(1) {
                    if generation == self.generation {
                        // Even the filter's last partial frame must not cross a gap (e.g. sleep).
                        playback.listen(false)
                        updatePlayback()
                        self.cancelScout()
                        self.goesOn()
                        if sentences.speaking { await self.lostSentence() }
                    }
                    self.speaking = false
                    generation = self.generation
                    pending = PlaybackFilter.Audio()
                    sentences.reset()
                    detector = await SplitDetector(vad)
                }
                if self.muted { pendingAt = at; continue }
                // Timed by the newest audio: what is left over came just before it.
                guard generation == self.generation, !Task.isCancelled else { continue }
                let lag = pending.detector.count + playback.latency
                pendingAt = at - .seconds(Double(lag) / Double(Sentences.rate))
                let audio = await playback.process(samples, at: at)
                guard generation == self.generation, !Task.isCancelled else { continue }
                pending.append(audio)
                switch sentences.watch(audio.transcription) {
                case .start:
                    if detector.keep, pause == nil, waiting == 0, follow == nil, Hearing.shared.hearsAhead {
                        self.scout(sentences.sofar + pending.transcription)
                    }
                case .sound:
                    self.cancelScout()
                    self.goesOn()
                case nil: break
                }
                while pending.detector.count >= Sentences.chunk {
                    let (strong, speech, ratios) = pending.take(Sentences.chunk)
                    let chunkAt = pendingAt
                    pendingAt = chunkAt + .seconds(Double(Sentences.chunk) / Double(Sentences.rate))
                    checkingChunk = true
                    let verdict = try? await detector.detect(strong, speech, ratios, speaking: sentences.speaking)
                    // Muted, stopped or reopened while the detector ran.
                    guard generation == self.generation, !Task.isCancelled else { break }
                    checkingChunk = false
                    guard let probability = verdict else { self.cancelScout(); self.goesOn(); continue }
                    let keep = detector.keep
                    for event in sentences.feed(speech, probability: probability, at: chunkAt) {
                        switch event {
                        case .started:
                            if let prior = follow, chunkAt - prior.end >= .milliseconds(512) { follow = nil }
                            lastGuess = .now
                            lastWords = lastGuess
                            openingHint = OpeningHint()
                            self.speaking = true
                            self.started()
                        case let .paused(samples):
                            scouting?.cancel(); scouting = nil
                            pauseEnd = pendingAt
                            if keep { self.hearAhead(samples) }
                        case .resumed: self.cancelScout(); self.goesOn()
                        case let .ended(samples, started, speech, ended):
                            self.speaking = false
                            self.cancelScout()
                            self.transcribe(keep ? samples : [], ended: self.pause) { Heard($0, started: started, speech: speech, ended: ended) }
                        }
                    }
                    let cadence: Duration = wantsGuesses() && ContinuousClock.now - lastWords < .seconds(2) ? .milliseconds(240) : .seconds(1)
                    if keep, sentences.speaking, ContinuousClock.now - lastGuess > cadence {
                        lastGuess = .now
                        self.guess(sentences.sofar)
                    }
                }
                openingHint.check(quiet: pause != nil && sentences.openingPause)
                if sentences.openingPause, let work = onPause {
                    onPause = nil
                    work()
                }
                if sentences.settled, let work = ready {
                    ready = nil
                    work()
                }
            }
        }
        return source
    }

    /// A sentence cut off by a gap in the sound: it counts as one with no words.
    private func lostSentence() async {
        await sentence(Heard("", started: .now, ended: .now))
    }

    // Cancellation does not interrupt an inference already in the speech engine. Join it
    // before guessing again, even on a pause immediately followed by more speech.
    private var lastWords = ContinuousClock.now
    private var inference: Task<String?, Never>?
    private func recognize(_ samples: [Float]) async -> String? {
        let previous = inference
        let task = Task {
            _ = await previous?.value
            guard !Task.isCancelled else { return nil as String? }
            return await Hearing.shared.guess(samples)
        }
        inference = task
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// A shorter sample is only for local planning and corroborated openings.
    private func scout(_ samples: [Float]) {
        scout { [weak self] in await self?.recognize(samples) }
    }

    func scout(_ decode: @escaping @MainActor () async -> String?) {
        guessing?.cancel()
        cancelScout()
        pauseTrace("level recognition started")
        scouting = Task { [weak self] in
            let words = await decode()
            guard let self, !Task.isCancelled else { return }
            scouting = nil
            guard let text = words else { return }
            pauseTrace("level recognition finished")
            hint(text)
        }
    }

    private func cancelScout() {
        openingHint.cancel()
        scouting?.cancel()
        scouting = nil
        hint(nil)
    }

    /// The words before a pause, while it lasts. Not behind another sentence, which goes first.
    private func hearAhead(_ samples: [Float]) {
        guard waiting == 0, Hearing.shared.hearsAhead else { return }
        guessing?.cancel()
        pauses += 1
        pause = pauses
        pauseTrace("recognition started")
        early.begin(pauses) { [weak self] in
            guard let self, let text = await recognize(samples), !Task.isCancelled else { return nil }
            // A fragment such as “and write hello” must not go to an agent preview by itself.
            openingHint.cancel()
            pauseTrace("recognition finished")
            if follow == nil { paused(text) }
            return text
        }
    }

    /// Recheck the request and front app at the audio boundary, not on a wall-clock timer.
    func whenSettled(open: @escaping () -> Void, _ work: @escaping () -> Void) {
        guard pause != nil else { return }
        if sentences.openingPause, !checkingChunk { open() } else { onPause = open }
        if sentences.settled, !checkingChunk { work() } else { ready = work }
    }

    /// Called by the matching dry run only. A resumed sentence cancels the dry run.
    func shorten(_ text: String) -> Bool {
        guard let pause, waiting == 0, !muted, sentences.settled,
              case let .ended(samples, started, speech, ended) = sentences.finishPause() else { return false }
        speaking = false
        transcribe(samples, ended: pause) { Heard($0, started: started, speech: speech, ended: ended) }
        // From the pause, however late in it this came: what follows within the usual quiet still belongs to it.
        follow = (text, pauseEnd)
        return true
    }

    /// The pause was not the end.
    private func goesOn() {
        guard pause != nil else { return }
        pause = nil
        ready = nil
        early.drop()
        resumed()
    }

    /// Sentences are transcribed one after another, so they arrive in the order they were said. `pause`: all was quiet
    /// since that one, so the words before it are the sentence's.
    private func transcribe(_ samples: [Float], ended pause: Int?, _ heard: @escaping (String) -> Heard) {
        self.pause = nil
        ready = nil
        guessing?.cancel()
        let previous = transcribing
        let prior = follow
        follow = nil
        let generation = generation
        waiting += 1
        transcribing = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            let known: String? = if let pause { await self?.early.take(pause) } else { nil }
            guard !Task.isCancelled else { return }
            // A cancelled scout may still be inside the model. Join it before a full decode.
            if known == nil { _ = await self?.inference?.value }
            guard !Task.isCancelled else { return }
            let text = samples.isEmpty ? "" : await Hearing.shared.transcribe(samples, known: known)
            guard let self, !Task.isCancelled, self.generation == generation else { return }
            // Keep preflight in transcript order. No head start for the next sentence until the device is known.
            var result = heard(text)
            if let prior, result.speech - prior.end < .milliseconds(512) {
                let joined = Continuation.after(prior.text, text)
                result = heard(joined)
                if joined != text {
                    result.following = prior.text
                }
            }
            await sentence(result)
            guard self.generation == generation else { return }
            waiting -= 1
            #if WRANGLE_VOICE_TEST
            heardCount += 1
            #endif
        }
    }

    /// The live text while someone speaks: Parakeet on what was said so far, at most one guess at a time, and
    /// none while a whole sentence waits for the recognizer.
    private func guess(_ samples: [Float]) {
        guard guessing == nil, scouting == nil, waiting == 0, pause == nil else { return }
        let generation = generation
        guessing = Task { [weak self] in
            defer { if self?.generation == generation { self?.guessing = nil } }
            guard let self, let text = await recognize(samples), !Task.isCancelled,
                  self.generation == generation else { return }
            if !Heard.words(text).isEmpty { lastWords = .now }
            openingHint.live = text
            partial(text)
        }
    }
}

/// Separate Silero histories share the model. No second inference or veto on raw audio.
struct SplitDetector {
    private let vad: VadManager
    private var state, sensitive: VadStreamState
    private(set) var votes = 0
    var keep: Bool { PlaybackFilter.keep(votes: votes) }

    init(_ vad: VadManager) async {
        self.vad = vad
        state = await vad.makeStreamState()
        sensitive = state
    }

    mutating func detect(_ strong: [Float], _ speech: [Float], _ ratios: [Float], speaking: Bool) async throws -> Float {
        let result = try await vad.processStreamingChunk(strong, state: state)
        state = result.state
        if !speaking { votes = 0 }
        if ratios.isEmpty || (ratios.allSatisfy { $0 == 1 } && strong == speech) {
            sensitive = state
            if result.probability >= Sentences.threshold { votes += ratios.isEmpty ? Sentences.chunk / 160 : ratios.count }
            return result.probability
        }
        let second = try? await vad.processStreamingChunk(speech, state: sensitive)
        if let second { sensitive = second.state }
        let vote = PlaybackFilter.vote(strong: result.probability, sensitive: second?.probability ?? 0, ratios: ratios)
        votes += vote.votes
        return vote.probability
    }
}

/// Converts one buffer, before its memory is used again.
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
