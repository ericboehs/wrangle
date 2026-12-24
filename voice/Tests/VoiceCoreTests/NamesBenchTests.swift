import FluidAudio
import Foundation
import Testing
import VoiceCore
@testable import wrangle_voice

/// Not part of an ordinary run: `WRANGLE_SPEECH_BENCH=DIR swift test --filter namesBench` has macOS voices say every
/// phrase into files in DIR, never aloud, and prints what each recognizer hears without the screen's names and with
/// them. It reads the speech model that is already there and fetches nothing. DIR/heard.tsv holds the same for
/// `soundBench` in vnc/.
private let folder = ProcessInfo.processInfo.environment["WRANGLE_SPEECH_BENCH"]

enum Bench {
    /// What a click on the name should be read as.
    static let named = [
        "Rose", "Earl", "Botsun Builder", "Nadia", "Theo", "Elsie", "Wren", "Pearl", "Sable", "Fern", "Otis", "Mabel",
        "Kestrel Reviewer", "Ghostty Fixer", "Wrangler", "Quill", "Odette", "Basil", "Hugo", "Ines", "Marlowe", "Juniper",
        "Sidekiq", "Flipper", "Datadog", "Lighthouse Triage", "Vets API", "Zephyr", "Cora", "Tuppence", "Rhys",
        "Brynn", "Kubernetes", "Sasha", "Maeve", "Saoirse",
    ]
    /// On the screen beside them.
    static let around = [
        "Save", "Cancel", "Issues", "Pull requests", "Settings", "Search", "Downloads", "New Tab", "Reload", "Share",
        "Sidebar", "Inbox", "Archive", "Format", "View", "Edit", "Window", "Help", "Actions", "Projects", "Wiki",
        "Insights", "Code", "Home", "Profile", "Billing", "Send", "Delete", "Filters", "Next", "Back", "Done",
    ]
    static let plain = [
        "Open Safari", "New tab", "Close this tab", "Scroll down", "Scroll up a little", "Press enter",
        "Press command shift T", "Click save", "Click cancel", "Click issues", "Click pull requests", "Hide Slack",
        "Select all", "Copy it", "Paste", "Go to the second tab", "Left half", "Maximize", "Click the settings button",
        "Type hello world", "Open Calculator, then type 12 plus 7", "Click downloads", "Double click the report",
        "Right click the file", "Scroll to the bottom", "Type the rows are full of early pearls",
        "Open notes and press command N", "Select the second paragraph", "Click next", "Click done", "Undo", "Reload",
        "What is on this page", "Click the search field", "Type I rose early to see the ferns", "Click rows",
        "Click the URL", "Click view", "Stop listening", "Yes",
    ]
    static let voices = ["Samantha", "Daniel", "Karen", "Moira"]

    static func say(_ text: String, _ voice: String, in folder: URL) throws -> URL {
        let safe = text.map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let file = folder.appendingPathComponent("\(voice)-\(String(safe)).wav")
        guard !FileManager.default.fileExists(atPath: file.path) else { return file }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", voice, "-o", file.path, "--data-format=LEI16@16000", text]
        try process.run()
        process.waitUntilExit()
        return file
    }

    static func same(_ a: String, _ b: String) -> Bool {
        func bare(_ text: String) -> String { clean(spoken(text)).lowercased().filter { $0.isLetter || $0.isNumber } }
        return bare(a) == bare(b)
    }
}

@Test(.enabled(if: folder != nil)) func namesBench() async throws {
    let base = URL(fileURLWithPath: try #require(folder))
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    try #require(AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .ultra), version: .ultra))
    let apps = await Parakeet.appNames()
    let screen = Vocabulary.screen(Bench.named + Bench.around, isWord: WordList.has)
    let parakeet = try await Parakeet.load(names: apps) { _ in }
    let phrases = Bench.named.map { ("name", "Click \($0)") } + Bench.plain.map { ("plain", $0) }
    // As many names as it ever gets, for the time they take.
    let most = Vocabulary.screen((0..<400).map { "\(Bench.named[$0 % 36]) \(Bench.around[$0 % 32])" }, isWord: WordList.has)
    var table = "", right = [String: Int](), took = [String: Duration](), files = 0
    let clock = ContinuousClock()
    for voice in Bench.voices {
        for (kind, phrase) in phrases {
            let samples = try AudioConverter().resampleAudioFile(path: try Bench.say(phrase, voice, in: base).path)
            files += 1
            var heard = [String]()
            for (engine, names, when) in [("parakeet", Expected(), "before"), ("parakeet", screen, "after"),
                                          ("parakeet", most, "with \(most.unusual.count + most.ordinary.count) names"),
                                          ("apple", Expected(), "before"), ("apple", screen, "after")] {
                let which = "\(engine) \(when)"
                let ready = engine == "apple" && !names.isEmpty ? try await Recognition(expecting: names.apple) : nil
                // Setting the names is done once for a screen, not for a sentence.
                if engine == "parakeet" { _ = try await parakeet.transcribe([], names: apps, screen: names) }
                let start = clock.now
                let plain = engine == "apple" && ready == nil ? try await Recognition() : nil
                let text = if let apple = ready ?? plain { try await apple.samples(samples) }
                    else { try await parakeet.transcribe(samples, names: apps, screen: names) }
                took[which, default: .zero] += clock.now - start
                if names == most { continue }
                if Bench.same(text, phrase) { right["\(which) \(kind)", default: 0] += 1 }
                heard.append(text)
            }
            table += ([kind, voice, phrase] + heard).joined(separator: "\t") + "\n"
            if Set(heard.map { $0.lowercased() }).count > 1 || !Bench.same(heard[1], phrase) {
                print("\(kind) \(voice) “\(phrase)”: parakeet \(heard[0]) -> \(heard[1]) | apple \(heard[2]) -> \(heard[3])")
            }
        }
    }
    try table.write(to: base.appendingPathComponent("heard.tsv"), atomically: true, encoding: .utf8)
    for (key, count) in right.sorted(by: { $0.key < $1.key }) { print("RIGHT \(key): \(count)") }
    for (key, time) in took.sorted(by: { $0.key < $1.key }) { print("TIME \(key): \(time / files) a phrase") }
    print("NAMES \(screen)")
}
