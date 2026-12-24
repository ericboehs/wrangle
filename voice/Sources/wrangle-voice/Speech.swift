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

    /// One sentence, 16 kHz mono samples.
    func samples(_ samples: [Float]) async throws -> String {
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(max(samples.count, 1))),
              let converter = AVAudioConverter(from: mono, to: format) else { throw Problem("No supported speech audio format.") }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData?[0].update(from: $0.baseAddress!, count: samples.count) }
        let (stream, source) = AsyncStream.makeStream(of: AnalyzerInput.self)
        if let converted = convert(buffer, converter) { source.yield(AnalyzerInput(buffer: converted)) }
        source.finish()
        async let text = results { _ in }
        if let end = try await analyzer.analyzeSequence(stream) {
            try await analyzer.finalizeAndFinish(through: end)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await text
    }

    func file(_ path: String) async throws -> String {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        async let text = results { _ in }
        try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
        return try await text
    }
}

