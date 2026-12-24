import AVFoundation
import CoreAudio
import Synchronization
import VoiceCore

/// One opening of the microphone: an audio engine that is made, started, looked at and closed only on a queue of its
/// kind, never on the main thread, as macOS can take many seconds over any of it. Openings of a kind take turns, so
/// one that was closed is gone before the next begins.
final class Mic: @unchecked Sendable {
    typealias Chunk = (samples: [Float], at: ContinuousClock.Instant, mic: Int)

    let id: Int
    let voiceProcessing: Bool
    let beat = Microphone.Beat()

    private static let processedQueue = DispatchQueue(label: "wrangle.voice.mic.processed", qos: .userInitiated)
    private static let plainQueue = DispatchQueue(label: "wrangle.voice.mic.plain", qos: .userInitiated)
    private var queue: DispatchQueue { voiceProcessing ? Self.processedQueue : Self.plainQueue }

    private let source: AsyncStream<Chunk>.Continuation
    private let level: @MainActor @Sendable (Int, Float) -> Void
    private let changed: @MainActor @Sendable (Int) -> Void
    /// Set at once by `close`, from any thread: nothing is heard after it, and an opening under way ends there.
    private let closed = Mutex(false)

    // Only on the queue.
    private var engine: AVAudioEngine?
    /// What the engine's tap and converter were made for.
    private var format: AVAudioFormat?
    private var devices = [AudioObjectID]()
    private var observer: NSObjectProtocol?

    init(id: Int, voiceProcessing: Bool, source: AsyncStream<Chunk>.Continuation,
         level: @escaping @MainActor @Sendable (Int, Float) -> Void,
         changed: @escaping @MainActor @Sendable (Int) -> Void) {
        self.id = id; self.voiceProcessing = voiceProcessing
        self.source = source; self.level = level; self.changed = changed
    }

    /// Returns once the engine runs. Sound may still take a while.
    func open() async throws {
        try await run { mic in
            try mic.stillWanted()
            let engine = AVAudioEngine()
            mic.engine = engine
            mic.devices = Mic.defaultDevices()
            // Posted on a thread of its own, and the engine must not be let go from inside it.
            mic.observer = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
            ) { [id = mic.id, changed = mic.changed] _ in Task { @MainActor in changed(id) } }
            if mic.voiceProcessing {
                try engine.inputNode.setVoiceProcessingEnabled(true)
                // Other apps' sound stays as loud as it can.
                engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration =
                    AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
            }
            try mic.listen(engine)
        }
    }

    /// Starts the same engine again after macOS stopped it, for the format it has now. Voice processing stays set up.
    func restart() async throws {
        try await run { mic in
            try mic.stillWanted()
            guard let engine = mic.engine else { throw Problem("No usable microphone.") }
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            mic.beat.clear()
            try mic.listen(engine)
        }
    }

    /// How the engine is, after something changed.
    func look() async -> (running: Bool, unchanged: Bool, sameDevices: Bool) {
        await withCheckedContinuation { done in
            queue.async { [self] in
                guard let engine else { return done.resume(returning: (false, false, false)) }
                let input = engine.inputNode
                done.resume(returning: (engine.isRunning,
                                        input.outputFormat(forBus: 0) == format
                                            && input.isVoiceProcessingEnabled == voiceProcessing,
                                        Mic.defaultDevices() == devices))
            }
        }
    }

    /// Nothing is heard from now on. The engine is stopped as soon as macOS lets go of whatever it is doing to it.
    func close() {
        closed.withLock { $0 = true }
        queue.async { [self] in tearDown() }
    }

    private func run(_ work: @escaping @Sendable (Mic) throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    try work(self)
                    done.resume()
                } catch {
                    tearDown()
                    done.resume(throwing: error)
                }
            }
        }
    }

    private func stillWanted() throws {
        if closed.withLock({ $0 }) { throw CancellationError() }
    }

    private func listen(_ engine: AVAudioEngine) throws {
        // Each step may have taken seconds: a microphone closed meanwhile is never started.
        try stillWanted()
        let input = engine.inputNode
        let native = input.outputFormat(forBus: 0)
        guard native.sampleRate > 0, native.channelCount > 0,
              let single = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: native.sampleRate, channels: 1,
                                         interleaved: false),
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: single, to: mono) else { throw Problem("No usable microphone.") }
        input.installTap(onBus: 0, bufferSize: 2048, format: native, block: tap(single, converter))
        format = native
        // Voice processing needs the output side running too.
        if voiceProcessing { _ = engine.outputNode }
        engine.prepare()
        try stillWanted()
        try engine.start()
        try stillWanted()
        // What is taken for processed must be: a spoken yes depends on it.
        if voiceProcessing, !input.isVoiceProcessingEnabled { throw Problem("Voice processing is not on.") }
    }

    private func tearDown() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard let engine else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
    }

    /// Channel one only (voice processing may give several), at 16 kHz, timed by when the hardware captured it.
    private func tap(_ single: AVAudioFormat, _ converter: AVAudioConverter) -> AVAudioNodeTapBlock {
        { [weak self] buffer, when in
            guard let self, !closed.withLock({ $0 }) else { return }
            // Without a sure time it could pass for newer than it is, so it is dropped.
            let ago = when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: mach_absolute_time())
                - AVAudioTime.seconds(forHostTime: when.hostTime) : nil
            guard let at = Microphone.captured(ago: ago, now: .now) else { return }
            guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0,
                  let first = AVAudioPCMBuffer(pcmFormat: single, frameCapacity: buffer.frameLength) else { return }
            first.frameLength = buffer.frameLength
            first.floatChannelData?[0].update(from: channel, count: Int(buffer.frameLength))
            let heard = Self.loudness(first)
            Task { @MainActor [id, level] in level(id, heard) }
            guard let output = convert(first, converter), let samples = output.floatChannelData else { return }
            beat.beat()
            source.yield((Array(UnsafeBufferPointer(start: samples[0], count: Int(output.frameLength))), at, id))
        }
    }

    /// The buffer's loudness from 0 (a quiet room) to 1 (speaking up).
    private static func loudness(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for index in 0 ..< Int(buffer.frameLength) { sum += samples[index] * samples[index] }
        let decibels = 10 * log10(max(sum / Float(buffer.frameLength), 1e-10))
        return min(max((decibels + 50) / 38, 0), 1)
    }

    /// The default input and output.
    private static func defaultDevices() -> [AudioObjectID] {
        [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice].map { selector in
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var device = AudioObjectID(kAudioObjectUnknown)
            var size = UInt32(MemoryLayout<AudioObjectID>.size)
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
            return device
        }
    }
}
