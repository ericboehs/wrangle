import FluidAudio
import Foundation
import Testing
import VoiceCore
@testable import wrangle_voice

/// Not part of an ordinary run: `WRANGLE_SPEECH_BENCH=DIR swift test --filter namesBench` has macOS voices say every
/// phrase into files in DIR, never aloud, and prints what each recognizer hears with the screen's names alone and with
/// the apps' after a verb too. It reads the speech model that is already there and fetches nothing. DIR/heard.tsv holds the same for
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
    /// Beside what is asked of apps, and with words that are apps' names too.
    static let other = [
        "Open the file", "Open a new window", "Open settings", "Hide the sidebar", "Hide it", "Go to the next page", "Go back",
        "Start over", "Switch to the next window", "Focus on the search field", "Bring up the menu", "Go to the calendar page",
        "Type I took some notes", "Type please send me the mail", "Type let me open a preview of the music", "Type we can start on Friday",
        "Type hide the signal from her", "Type she started the slack channel", "Type the launch party is at home",
        "Type go to the clock and open the books", "Open Photoshop", "Open Spotify", "Open Firefox", "Open Notion",
    ]
    /// Asked for with “Open”, “Switch to” and “Hide”. The first are names of their own, the others ordinary words.
    static let apps = [
        "Botsun", "Ghostty", "Raycast", "TextEdit", "Xcode", "Obsidian", "Typora", "Hammerspoon", "Itsycal", "iTerm",
        "MacWhisper", "Safari", "Discord", "Google Chrome", "FaceTime", "Claude", "ChatGPT", "Notes", "Slack", "Calendar",
        "Preview", "Mail", "Music", "Reminders", "Signal", "Cursor", "Messages", "System Settings",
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
    let names = await Parakeet.appNames()
    // The apps of this Mac, and those of the bench if it lacks some.
    let apps = Vocabulary.apps(await Parakeet.apps() + Bench.apps, isWord: WordList.has)
    let screen = Vocabulary.screen(Bench.named + Bench.around, isWord: WordList.has)
    let parakeet = try await Parakeet.load(names: names) { _ in }
    let phrases = Bench.named.map { ("name", "Click \($0)") } + Bench.plain.map { ("plain", $0) } + Bench.other.map { ("other", $0) }
        + Bench.apps.flatMap { app in ["Open", "Switch to", "Hide"].map { ("app", "\($0) \(app)") } }
    // As many names as it ever gets, for the time they take.
    let most = Vocabulary.screen((0..<400).map { "\(Bench.named[$0 % 36]) \(Bench.around[$0 % 32])" }, isWord: WordList.has)
    let ways: [(which: String, names: Expected, apps: ExpectedApps)] = [
        ("parakeet before", screen, ExpectedApps()), ("parakeet after", screen, apps),
        ("apple before", screen, ExpectedApps()), ("apple after", screen, apps),
        ("apple with 10 apps", screen, ExpectedApps(unusual: Array(apps.unusual.prefix(10)))),
        ("parakeet with \(most.unusual.count + most.ordinary.count) names", most, apps),
    ]
    var table = "", right = [String: Int](), took = [String: Duration](), files = 0
    let clock = ContinuousClock()
    for voice in Bench.voices {
        for (kind, phrase) in phrases {
            let samples = try AudioConverter().resampleAudioFile(path: try Bench.say(phrase, voice, in: base).path)
            files += 1
            var heard = [String]()
            for (which, screen, apps) in ways {
                let apple = which.hasPrefix("apple") ? try await Recognition(expecting: screen.apple(with: apps)) : nil
                // Setting the names is done once for a screen, not for a sentence.
                if apple == nil { _ = try await parakeet.transcribe([], names: names, apps: apps, screen: screen) }
                let start = clock.now
                let text = if let apple { try await apple.samples(samples) }
                    else { try await parakeet.transcribe(samples, names: names, apps: apps, screen: screen) }
                took[which, default: .zero] += clock.now - start
                if screen == most { continue }
                if Bench.same(text, phrase) { right["\(kind) \(which)", default: 0] += 1 }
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
    print("NAMES \(screen.parakeet.count) for the screen, \(apps.unusual.count) + \(apps.ordinary.count) apps, \(apps.parakeet.count) for them")
}
