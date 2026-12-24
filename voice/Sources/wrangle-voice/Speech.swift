import AVFoundation
import Speech

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

// A fresh analyzer per utterance. Only final segments are used for commands.
struct Recognition {
    let transcriber: SpeechTranscriber
    let analyzer: SpeechAnalyzer

    init() async throws {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.installedLocales.first(where: {
                  $0.language == Locale(identifier: "en_US").language
              }) else { throw Problem("On-device SpeechTranscriber unavailable. Install US English speech on this Mac.") }
        transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
        analyzer = SpeechAnalyzer(modules: [transcriber])
    }

    func results(_ partial: @MainActor @Sendable (String) -> Void) async throws -> String {
        var text = ""
        for try await result in transcriber.results {
            let segment = String(result.text.characters)
            await partial(text + segment)
            if result.isFinal { text += segment }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func file(_ path: String) async throws -> String {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        async let text = results { _ in }
        try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
        return try await text
    }
}

@MainActor
final class Microphone {
    private let engine = AVAudioEngine()
    private let (stream, source) = AsyncStream.makeStream(of: AnalyzerInput.self)
    private let recorded = Recorded()
    private var finished = false

    func finish() {
        finished = true
        if engine.isRunning {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        source.finish()
    }

    func listen(_ partial: @escaping @MainActor @Sendable (String) -> Void,
                level: @escaping @MainActor @Sendable (Float) -> Void) async throws -> String {
        defer { finish() }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Problem("Allow Microphone access for Wrangle Voice.") }
        guard !finished else { return "" }
        let recognition = try await Recognition()
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [recognition.transcriber])
        else { throw Problem("No supported speech audio format.") }
        guard !finished else { return "" }
        let input = engine.inputNode
        let native = input.outputFormat(forBus: 0)
        guard native.sampleRate > 0, native.channelCount > 0,
              let converter = AVAudioConverter(from: native, to: format) else { throw Problem("No usable microphone.") }
        // Parakeet hears the whole recording at once when it is sent: 16 kHz mono.
        let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)
        let keeper = Hearing.shared.wantsAudio ? mono.flatMap { AVAudioConverter(from: native, to: $0) } : nil
        input.installTap(onBus: 0, bufferSize: 1024, format: native,
                         block: Self.tap(converter, source, level, keeper.map { ($0, recorded) }))
        try engine.start()
        async let text = recognition.results(partial)
        if let end = try await recognition.analyzer.analyzeSequence(stream) {
            try await recognition.analyzer.finalizeAndFinish(through: end)
        } else {
            await recognition.analyzer.cancelAndFinishNow()
            return ""
        }
        let apple = try await text
        try Task.checkCancellation()
        return await Hearing.shared.choose(apple: apple, samples: recorded.take())
    }

    // Convert on the serial audio callback before AVAudioEngine reuses its buffer.
    nonisolated private static func tap(_ converter: AVAudioConverter, _ source: AsyncStream<AnalyzerInput>.Continuation,
                                        _ level: @escaping @MainActor @Sendable (Float) -> Void,
                                        _ keeper: (AVAudioConverter, Recorded)?) -> AVAudioNodeTapBlock {
        { buffer, _ in
            let heard = loudness(buffer)
            Task { @MainActor in level(heard) }
            if let output = convert(buffer, converter) { source.yield(AnalyzerInput(buffer: output)) }
            if let (mono, recorded) = keeper, let output = convert(buffer, mono), let samples = output.floatChannelData {
                recorded.append(UnsafeBufferPointer(start: samples[0], count: Int(output.frameLength)))
            }
        }
    }

    nonisolated private static func convert(_ buffer: AVAudioPCMBuffer, _ converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        let format = converter.outputFormat
        let frames = ceil(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate)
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

    /// What the microphone heard, kept on the audio thread and read after it stops. At most a minute.
    final class Recorded: @unchecked Sendable {
        private let lock = NSLock()
        private var samples = [Float]()

        func append(_ more: UnsafeBufferPointer<Float>) {
            lock.withLock { if samples.count < 16_000 * 70 { samples.append(contentsOf: more) } }
        }

        func take() -> [Float] { lock.withLock { defer { samples = [] }; return samples } }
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
