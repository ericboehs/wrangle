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
    private var finished = false

    func finish() {
        finished = true
        if engine.isRunning {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        source.finish()
    }

    func listen(_ partial: @escaping @MainActor @Sendable (String) -> Void) async throws -> String {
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
        input.installTap(onBus: 0, bufferSize: 1024, format: native, block: Self.tap(converter, source))
        try engine.start()
        async let text = recognition.results(partial)
        if let end = try await recognition.analyzer.analyzeSequence(stream) {
            try await recognition.analyzer.finalizeAndFinish(through: end)
        } else {
            await recognition.analyzer.cancelAndFinishNow()
            return ""
        }
        return try await text
    }

    // Convert on the serial audio callback before AVAudioEngine reuses its buffer.
    nonisolated private static func tap(_ converter: AVAudioConverter, _ source: AsyncStream<AnalyzerInput>.Continuation) -> AVAudioNodeTapBlock {
        { buffer, _ in
            let format = converter.outputFormat
            let frames = ceil(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate)
            guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
            var supplied = false
            let status = converter.convert(to: output, error: nil) { _, state in
                state.pointee = supplied ? .noDataNow : .haveData
                if supplied { return nil }
                supplied = true
                return buffer
            }
            if status != .error, output.frameLength > 0 { source.yield(AnalyzerInput(buffer: output)) }
        }
    }
}
