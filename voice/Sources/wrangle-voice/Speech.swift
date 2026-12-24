import AVFoundation
import Speech
import VoiceCore

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

// A fresh analyzer per utterance. Only final segments are used for commands.
struct Recognition: Sendable {
    let analyzer: SpeechAnalyzer
    private let module: any SpeechModule
    private let read: @Sendable () async throws -> String

    init() async throws {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.installedLocales.first(where: {
                  $0.language == Locale(identifier: "en_US").language
              }) else { throw Problem("On-device SpeechTranscriber unavailable. Install US English speech on this Mac.") }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
        module = transcriber
        analyzer = SpeechAnalyzer(modules: [transcriber])
        read = {
            var text = ""
            for try await result in transcriber.results where result.isFinal { text += String(result.text.characters) }
            return text
        }
    }

    /// Expects `names`: Apple's dictation, as the transcriber above takes names and makes nothing of them. Getting it
    /// ready takes up to half a second, so it is done before anyone speaks. Nil when dictation is not installed.
    init?(expecting names: [String]) async throws {
        guard let locale = await DictationTranscriber.installedLocales.first(where: {
            $0.language == Locale(identifier: "en_US").language
        }) else { return nil }
        let dictation = DictationTranscriber(locale: locale, contentHints: [.shortForm], transcriptionOptions: [.punctuation],
                                             reportingOptions: [.volatileResults], attributeOptions: [])
        module = dictation
        analyzer = SpeechAnalyzer(modules: [dictation])
        read = {
            // Its results are never marked final: a later one takes the place of those it covers.
            var said = [(range: CMTimeRange, text: String)]()
            for try await result in dictation.results {
                said.removeAll { result.range.containsTimeRange($0.range) || $0.range.containsTimeRange(result.range) }
                said.append((result.range, String(result.text.characters).trimmingCharacters(in: .whitespaces)))
            }
            return said.map(\.text).joined(separator: " ")
        }
        let context = AnalysisContext()
        context.contextualStrings[.general] = names
        try await analyzer.setContext(context)
        try await analyzer.prepareToAnalyze(in: await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [dictation]))
    }

    private func results() async throws -> String {
        try await read().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One sentence, 16 kHz mono samples.
    func samples(_ samples: [Float]) async throws -> String {
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]),
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(max(samples.count, 1))),
              let converter = AVAudioConverter(from: mono, to: format) else { throw Problem("No supported speech audio format.") }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData?[0].update(from: $0.baseAddress!, count: samples.count) }
        let (stream, source) = AsyncStream.makeStream(of: AnalyzerInput.self)
        if let converted = convert(buffer, converter) { source.yield(AnalyzerInput(buffer: converted)) }
        source.finish()
        async let text = results()
        if let end = try await analyzer.analyzeSequence(stream) {
            try await analyzer.finalizeAndFinish(through: end)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await text
    }

    func file(_ path: String) async throws -> String {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        async let text = results()
        try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
        return try await text
    }
}

/// Apple's recognizer for the next sentence, got ready with the names on the screen while nobody speaks.
@MainActor
final class AppleSpeech {
    private var names = [String]()
    private var ready: Recognition?
    private var making: Task<Void, Never>?

    /// Empty for none: what was ready goes, and nothing is prepared.
    func expect(_ names: [String]) {
        guard names != self.names else { return }
        self.names = names
        drop()
        prepare()
    }

    private func drop() {
        making?.cancel()
        making = nil
        if let old = ready { Task { await old.analyzer.cancelAndFinishNow() } }
        ready = nil
    }

    private func prepare() {
        making?.cancel()
        guard !names.isEmpty else { return }
        making = Task { [names] in
            let made = try? await Recognition(expecting: names)
            guard !Task.isCancelled, names == self.names else { await made?.analyzer.cancelAndFinishNow(); return }
            ready = made
        }
    }

    /// The names' if it is ready, else at once the plain one: a sentence never waits for it.
    func samples(_ samples: [Float]) async throws -> String {
        guard let recognition = ready else { return try await Recognition().samples(samples) }
        ready = nil
        defer { prepare() }
        if let text = try? await recognition.samples(samples) { return text }
        try Task.checkCancellation()
        return try await Recognition().samples(samples)
    }
}
