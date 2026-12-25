import AppKit
import FluidAudio
import VoiceCore

/// Parakeet Ultra on the Neural Engine. One manager, so one recording at a time.
actor Parakeet {
    private let manager = AsrManager(config: .default)
    private var names: [String]?
    private var apps = ExpectedApps()
    private var screen = Expected()

    static func load(names: [String]?, progress: @escaping @Sendable (DownloadProgress) -> Void) async throws -> Parakeet {
        let folder = AsrModels.defaultCacheDirectory(for: .ultra)
        if !AsrModels.modelsExist(at: folder, version: .ultra) { try await download(to: folder, progress) }
        // Every start, and right after a download: the folder is the user's to write. Then from there and nowhere else.
        try SpeechModel.parakeetUltra.check(folder)
        let parakeet = Parakeet()
        try await parakeet.manager.loadModels(AsrModels.loadLocal(from: folder, version: .ultra))
        // The first decode compiles for the Neural Engine: do it now, not on the user's first command.
        _ = try await parakeet.transcribe([Float](repeating: 0, count: 16_000), names: names)
        return parakeet
    }

    /// The very commit whose digests the app has. FluidAudio leaves a note of the commit in the folder, which would make
    /// other apps that share the folder fetch it all again, so the note goes once the download is whole.
    private static func download(to folder: URL, _ progress: @escaping @Sendable (DownloadProgress) -> Void) async throws {
        ModelRegistry.revisionOverrides[Repo.parakeetUltra.rawValue] = SpeechModel.parakeetUltra.revision
        defer { ModelRegistry.revisionOverrides[Repo.parakeetUltra.rawValue] = nil }
        try await ModelHub.download(.parakeetUltra, to: folder.deletingLastPathComponent(), progressHandler: progress)
        try? FileManager.default.removeItem(at: folder.appending(path: ".fluidaudio-revision"))
    }

    /// 16 kHz mono samples. `names`: names to listen for anywhere, or nil for none. `apps`: those to listen for after
    /// “open” and the like. `screen`: the names on the screen.
    func transcribe(_ samples: [Float], names: [String]?, apps: ExpectedApps = ExpectedApps(),
                    screen: Expected = Expected()) async throws -> String {
        if names != self.names || apps != self.apps || screen != self.screen {
            self.names = names
            self.apps = apps
            self.screen = screen
            let terms = (names.map { Vocabulary.terms($0, isWord: WordList.has) } ?? []) + apps.parakeet + screen.parakeet
            await manager.setCustomVocabulary(terms.map { CustomVocabularyTerm(text: $0) })
        }
        // The shortest audio Parakeet takes is 0.3 s; a tap with nothing said is padded with silence.
        let audio = samples + [Float](repeating: 0, count: max(0, 16_000 - samples.count))
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        return try await manager.transcribe(audio, decoderState: &state, language: .english).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The names to expect anywhere: of the user's agents, then of the apps.
    @MainActor static func appNames() -> [String] { AgentDesk.names + apps() }

    @MainActor static func expectedApps() -> ExpectedApps { Vocabulary.apps(apps(), isWord: WordList.has) }

    /// Installed and running apps, running first. Listing the folders takes a few milliseconds.
    @MainActor static func apps() -> [String] {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
            .compactMap(\.localizedName)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications",
                       "/System/Applications/Utilities", home + "/Applications"]
        let installed = folders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".app") }
                .map { String($0.dropLast(4)) }.sorted()
        }
        return running + installed
    }
}

/// Ordinary English words, read once.
enum WordList {
    private static let words: Set<String> = {
        let text = (try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8)) ?? ""
        return Set(text.split(separator: "\n").map { $0.lowercased() })
    }()

    static func has(_ word: String) -> Bool { words.contains(word) }
}

enum Engine: String { case parakeet, apple }

/// Which recognizer's words are used, and the state of Parakeet's model.
@MainActor
final class Hearing {
    static let shared = Hearing()

    private enum State { case off, loading(String), ready(Parakeet), failed(String) }

    var engine = Engine.parakeet
    var keep: URL?
    var vocabulary = true
    /// Tells the user something while the app is idle.
    var announce: ((String, Panel.Style) -> Void)?
    private var state = State.off { didSet { prepareApple() } }
    private var note: String?
    private var screen = Expected()
    /// A session listens: only then does Apple's recognizer keep the names ready.
    var listening = false { didSet { if listening != oldValue { prepareApple() } } }
    private let apple = AppleSpeech()

    /// The names on the screen now, for the sentences from here on.
    func expect(_ names: Expected) {
        screen = vocabulary ? names : Expected()
        prepareApple()
    }

    /// Apple's recognizer gets them ready only while it is the one that hears.
    private func prepareApple() {
        var hears = true
        if engine == .parakeet, keep == nil, case .ready = state { hears = false }
        guard hears, vocabulary, listening else { return apple.expect([]) }
        apple.expect(screen.apple(with: Parakeet.expectedApps()))
    }

    /// Takes the leading `--speech ENGINE`, `--keep DIR` and `--no-vocabulary` and returns the rest.
    func configure(_ args: [String]) throws -> [String] {
        var rest = args[...]
        while let flag = rest.first, ["--speech", "--keep", "--no-vocabulary"].contains(flag) {
            rest.removeFirst()
            if flag == "--no-vocabulary" { vocabulary = false; continue }
            guard let value = rest.popFirst() else { throw Problem("\(flag) needs a value") }
            if flag == "--keep" { keep = URL(fileURLWithPath: value); continue }
            guard let chosen = Engine(rawValue: value) else { throw Problem("--speech is parakeet or apple") }
            engine = chosen
        }
        return Array(rest)
    }

    /// Loads Parakeet in the background, downloading it the first time.
    func warm() {
        guard engine == .parakeet, case .off = state else { return }
        state = .loading("loading")
        let fresh = !AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .ultra), version: .ultra)
        if fresh { announce?("Downloading the speech model\nParakeet Ultra, about 630 MB, once. Apple's speech is used until it is ready.", .working) }
        let names = vocabulary ? Parakeet.appNames() : nil
        Task {
            do {
                let parakeet = try await Parakeet.load(names: names) { progress in
                    guard case .downloading = progress.phase else { return }
                    let percent = Int(progress.fractionCompleted * 100)
                    Task { @MainActor in Hearing.shared.downloaded(percent) }
                }
                state = .ready(parakeet)
                if fresh { announce?("✓ Speech model ready", .done) }
            } catch {
                state = .failed(error.localizedDescription)
                announce?("Parakeet could not load\n\(error.localizedDescription)\nUsing Apple's speech.", .failure)
            }
        }
    }

    private var shown = -1

    private func downloaded(_ percent: Int) {
        guard case .loading = state, percent / 10 != shown / 10 else { return }
        shown = percent
        state = .loading("downloading, \(percent)%")
        announce?("Downloading the speech model \(percent)%\nApple's speech is used until it is ready.", .working)
    }

    /// One sentence's words: Parakeet's when it is ready, else Apple's, with a note saying so. Empty when
    /// neither heard anything. `known`: Parakeet's words for them, from the pause that ended them.
    func transcribe(_ samples: [Float], known: String? = nil) async -> String {
        var heard = known
        var problem: String?
        if engine == .parakeet, known == nil {
            switch state {
            case .ready(let parakeet):
                let names = vocabulary ? Parakeet.appNames() : nil
                let apps = vocabulary ? Parakeet.expectedApps() : ExpectedApps()
                do { heard = try await parakeet.transcribe(samples, names: names, apps: apps, screen: screen) } catch {
                    problem = "Parakeet failed: \(error.localizedDescription)"
                }
            case .loading(let step): problem = "The speech model is still \(step)."
            case .failed(let reason): problem = "Parakeet could not load: \(reason)"
            case .off: problem = "Parakeet is off."
            }
        }
        // Dropped meanwhile (a call began, the session ended): nothing of it is kept.
        guard !Task.isCancelled else { return "" }
        var second = ""
        if heard == nil || keep != nil {
            do { second = try await apple.samples(samples) } catch {
                problem = [problem, error.localizedDescription].compactMap { $0 }.joined(separator: " ")
            }
        }
        if let keep, !Task.isCancelled {
            let name = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            do {
                try VoiceCore.keep(samples, heard: ["apple": second, "parakeet": heard ?? problem ?? ""],
                                   in: keep, name: name)
            } catch { note = "Could not keep the recording: \(error.localizedDescription)" }
        }
        if let heard { return heard }
        if engine == .parakeet, let problem { note = "Used Apple's speech. " + problem }
        return second
    }

    /// Whether to listen ahead in a pause: Parakeet only. Apple's recognizer gets ready for one sentence at a time.
    var hearsAhead: Bool { if engine == .parakeet, case .ready = state { true } else { false } }

    /// What was said so far, for the live text and in a pause: Parakeet only, never Apple. Nothing of it is kept.
    func guess(_ samples: [Float]) async -> String? {
        guard engine == .parakeet, case .ready(let parakeet) = state else { return nil }
        let names = vocabulary ? Parakeet.appNames() : nil
        let apps = vocabulary ? Parakeet.expectedApps() : ExpectedApps()
        return try? await parakeet.transcribe(samples, names: names, apps: apps, screen: screen)
    }

    /// What the last recording's panel should add, once.
    func take() -> String? {
        defer { note = nil }
        return note
    }
}
