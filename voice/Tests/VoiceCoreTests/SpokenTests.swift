import Testing
import Foundation
import VoiceCore

// What Parakeet writes, and what `wrangle do` must be given.
@Test func parakeetPunctuation() {
    let heard = [
        "Hide Slack.": "Hide Slack",
        "Open Ghostty.": "Open Ghostty",
        "Open GitHub dot com.": "Open GitHub.com",
        "Open github.com.": "Open github.com",
        "Opengithub.com": "Open github.com",
        "OpenGitHub.com.": "Open GitHub.com",
        "Hide Slack, then openexample.org.": "Hide Slack, then open example.org",
        "Open Openai.com": "Open Openai.com",
        "Press Command-Shift-T.": "Press Command Shift T",
        "Press command shift T.": "Press command shift T",
        "Press Ctrl-Option-Space.": "Press Ctrl Option Space",
        "Open github dot com, then press command-L.": "Open github.com, then press command L",
        "Click Submit.": "Click Submit",
        "Double-click Save.": "Double click Save",
        "Right-click the File menu.": "Right click the File menu",
        "Open Safari. Then press Enter.": "Open Safari, Then press Enter",
        "Open Safari. Type hello.": "Open Safari, Type hello",
        "Click the Send button.": "click Send",
        "Type “Mr. Smith-Jones. Then go dot com”": "Type “Mr. Smith-Jones. Then go dot com”",
        #"Type "co-op. Click", then press Enter."#: #"Type "co-op. Click", then press Enter"#,
    ]
    for (said, request) in heard { #expect(clean(spoken(said)) == request, "\(said)") }
    // Ordinary text is left alone.
    #expect(spoken("Type Dear Ann. I am well.") == "Type Dear Ann. I am well.")
    #expect(spoken("Type I stayed. And slept. Go home. Right now.") == "Type I stayed. And slept. Go home. Right now.")
    // A quote in the text does not end it; a command after it does.
    #expect(spoken("Type “Hello” he said. And left. Go home.") == "Type “Hello” he said. And left. Go home.")
    #expect(spoken("Type “a” or “b” now. And go.") == "Type “a” or “b” now. And go.")
    #expect(spoken("Type “a”, then click “b”. And go back.") == "Type “a”, then click “b”, And go back.")
    #expect(spoken("Type “a”, then click Save. And go back.") == "Type “a”, then click Save, And go back.")
    #expect(spoken("Click “type”. And go back.") == "Click “type”, And go back.")
    #expect(spoken("Type a dot com bubble") == "Type a dot com bubble")
    #expect(spoken("Type the shift-work rota") == "Type the shift-work rota")
}

@Test func vocabularyKeepsOnlyUnusualNames() {
    // As in /usr/share/dict/words: no plurals, no -ing.
    let words: Set = ["note", "slack", "music", "visual", "studio", "code", "safari", "mail", "word", "system",
                      "setting", "home", "page", "keynote", "finder", "zoom", "book", "preview", "map", "screen",
                      "share", "reminder", "message", "memory", "shortcut"]
    let names = ["Xcode", "Ghostty", "Slack", "Notes", "Visual Studio Code", "System Settings", "Safari", "1Password",
                 "Microsoft Word", "Xcode", "zoom", "Mail", "Pi", "App (Beta)", "A Very Long Application Name Here",
                 "Finder", "Home", "OmniFocus 4", "Screen Sharing", "Reminders", "Messages", "Memories", "Shortcuts"]
    let terms = Vocabulary.terms(names) { words.contains($0) }
    #expect(terms == Vocabulary.commands + ["Xcode", "Ghostty", "1Password", "Microsoft Word", "OmniFocus 4"])
    let many = (0..<500).map { "Zqx\($0)" }
    #expect(Vocabulary.terms(many) { _ in false }.count == Vocabulary.commands.count + Vocabulary.most)
}

@Test func keptRecordingsArePrivate() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("keep-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    let dir = base.appendingPathComponent("voice")
    try keep([0, 0.5, -1, 2], heard: ["apple": "hide slack", "parakeet": "Hide Slack."], in: dir, name: "one")
    func mode(_ url: URL) throws -> Int {
        try (FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }
    #expect(try mode(dir) == 0o700)
    let sound = dir.appendingPathComponent("one.wav"), words = dir.appendingPathComponent("one.json")
    #expect(try mode(sound) == 0o600)
    #expect(try mode(words) == 0o600)
    let data = try Data(contentsOf: sound)
    #expect(data.count == 44 + 8)
    #expect(data.prefix(4) == Data("RIFF".utf8))
    #expect(Array(data.suffix(8)) == [0, 0, 0xFF, 0x3F, 0x01, 0x80, 0xFF, 0x7F])
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: words)) as? [String: String]
    #expect(json?["parakeet"] == "Hide Slack.")
}
