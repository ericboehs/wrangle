import Foundation

/// Writes a recognizer's punctuation and spelling the way `wrangle do` reads a request. Parakeet writes sentences:
/// "Press Command-Shift-T.", "Double-click Save.", "Open GitHub dot com. Then hide Slack." Quoted text is kept as said.
public func spoken(_ transcript: String) -> String {
    // No rewriting “dot com” or key names inside literal address-bar text.
    if transcript.contains(/(?i)\b(?:address|url)\s+bar\b/), transcript.contains(/(?i)\btype\b/) { return transcript }
    let rules: [(String, String)] = [
        (#"(?i)\b(double|right)-(click)\b"#, "$1 $2"),
        // "github dot com", at the end of a clause: an address, not words to type.
        (#"(?i)\s+dot\s+(com|org|net|io|dev|app|gov|edu|co|ai|us)\b(?=\s*(?:[.,!?]|$|\s(?:then|and)\b))"#, ".$1"),
        // Both recognizers write "open github dot com" as "Opengithub.com" or "OpenGitHub.com".
        (#"(?i)(^|,\s*|\b(?:then|and)\s+)(open)(?=[a-z0-9-]+\.(?:com|org|net|io|dev|app|gov|edu|co|ai|us)\b)"#, "$1$2 "),
        // A sentence that ends before another command, as Parakeet writes two of them.
        (#"(?i)[.!?;]+\s+(?=(?:then|press|hit|click|(?:double|right)\s+click|type|open|hide|scroll|switch\s+to|go\s+to\s+\S+\.\w+)\b)"#, ", "),
        (#"\s{2,}"#, " "),
    ]
    // "And", "go" and the like begin ordinary sentences too, so after "type" they are left as said.
    let sentence = #"(?is)\G((?:(?!\btype\b).)*?)[.!?;]+\s+(?=(?:and|go|switch|double|right)\b)"#
    // Where words to type that hold a quote are over: a "then", or another command.
    let typed = #"(?i)\bthen\b|(?:[,.!?;]|\band)\s+(?:press|hit|(?:(?:double|right)\s+)?click|open|launch|hide|scroll|switch\s+to)\b"#
    var typing = false
    var result = ""
    var start = transcript.startIndex
    // command-shift-T: keys held together, as the words "command shift T". "shift-work" is a word.
    let held = /(?i)\b(?:command|cmd|control|ctrl|option|alt|shift)(?:-(?:command|cmd|control|ctrl|option|alt|shift))*-(?:[a-z0-9]|f\d{1,2}|enter|return|escape|esc|tab|space|backspace|delete|up|down|left|right|home|end)\b/
    func plain(_ part: Substring) -> String {
        let keys = String(part).replacing(held) { $0.output.replacingOccurrences(of: "-", with: " ") }
        let text = rules.reduce(keys) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: .regularExpression) }
        guard let from = typing ? text.range(of: typed, options: .regularExpression)?.lowerBound : text.startIndex
        else { return text }
        let rest = String(text[from...]).replacingOccurrences(of: sentence, with: "$1, ", options: .regularExpression)
        let type = rest.matches(of: /(?i)\btype\b/).last?.range.lowerBound
        typing = type.map { String(rest[$0...]).range(of: typed, options: .regularExpression) == nil } ?? false
        return text[..<from] + rest
    }
    for quote in transcript.matches(of: /"[^"]*"|“[^”]*”/) {
        result += plain(transcript[start..<quote.range.lowerBound]) + quote.output
        start = quote.range.upperBound
    }
    return result + plain(transcript[start...])
}

/// The names on the screen to listen for. One with a word of its own (Botsun Builder) counts wherever it is said, as an
/// app's does. One of ordinary words (Rose, Earl) would replace them in other speech, so it counts only after “click”.
public struct Expected: Equatable, Sendable {
    public var unusual = [String](), ordinary = [String]()
    public init(unusual: [String] = [], ordinary: [String] = []) { self.unusual = unusual; self.ordinary = ordinary }

    public var isEmpty: Bool { unusual.isEmpty && ordinary.isEmpty }

    /// Parakeet favours the next piece of a term once the pieces before it were heard.
    public var parakeet: [String] {
        unusual + (unusual + ordinary).flatMap { ["click \($0)", "click on \($0)", "click the \($0)"] }
    }

    /// Apple's dictation takes about 9 ms a phrase to get ready, so fewer.
    public static let mostForApple = 50
    public var apple: [String] { apple(with: ExpectedApps()) }

    /// With the first of the apps: names with unusual words, which it would not spell, and of those the running ones.
    public func apple(with apps: ExpectedApps) -> [String] {
        let screen = unusual + ordinary.map { "click \($0)" }
        return Vocabulary.commands + screen.prefix(Self.mostForApple) + apps.apple.prefix(ExpectedApps.mostForApple)
    }
}

/// The apps to listen for after a verb people use with one: “Open Botsun” came out as “Open Botswana”, though the name
/// was expected by itself. One of ordinary words (Notes, Slack) counts only there.
public struct ExpectedApps: Equatable, Sendable {
    public var unusual = [String](), ordinary = [String]()
    public var verbs = ExpectedApps.verbs
    public init(unusual: [String] = [], ordinary: [String] = [], verbs: [String] = ExpectedApps.verbs) {
        self.unusual = unusual; self.ordinary = ordinary; self.verbs = verbs
    }

    /// The rest that a request takes (launch, start, focus, go to, bring up) made each sentence 30 ms slower and heard no
    /// more: after those only the sound of the name helps.
    public static let verbs = ["open", "switch to", "hide"]
    public static let most = 150
    /// Beside the screen's names, which these must not push out.
    public static let mostForApple = 20

    public var isEmpty: Bool { unusual.isEmpty && ordinary.isEmpty }
    public var parakeet: [String] { (unusual + ordinary).flatMap { name in verbs.map { "\($0) \(name)" } } }
    public var apple: [String] { unusual + ordinary.map { "open \($0)" } }
}

/// What the recognizer is told to listen for: the words of a command, and app names it would not otherwise spell.
/// Decode-time bias cannot be undone, so an app named with ordinary words (Notes, Slack, Visual Studio Code) is left
/// out: it would only pull ordinary speech towards its name, and the recognizer already spells those words.
public enum Vocabulary {
    public static let commands = ["click", "double click", "right click", "press", "type", "hide", "scroll",
                                  "command", "shift", "option", "control", "escape", "backspace"]
    public static let most = 100

    /// `names` in order of preference (running apps first). `isWord` answers for one lowercase word.
    public static func terms(_ names: [String], isWord: (String) -> Bool) -> [String] {
        var seen = Set(commands)
        var kept = [String]()
        for raw in names {
            let name = raw.trimmingCharacters(in: .whitespaces)
            let words = name.split(separator: " ").map { $0.lowercased() }
            guard kept.count < most, (1...3).contains(words.count), (4...30).contains(name.count),
                  name.wholeMatch(of: /[\p{L}\p{N}][\p{L}\p{N} .&+'-]*/) != nil,
                  name.filter(\.isLetter).count >= 3,
                  words.contains(where: { !ordinary(String($0), isWord) }),
                  seen.insert(name.lowercased()).inserted
            else { continue }
            kept.append(name)
        }
        return commands + kept
    }

    /// What to listen for of the names on the screen. Never a risky one: nothing is to be heard as Send that was not.
    public static func screen(_ names: [String], isWord: (String) -> Bool) -> Expected {
        var seen = Set<String>()
        var unusual = [String](), ordinary = [String]()
        for raw in names {
            guard let name = ScreenNames.usable(raw), !Risk.mentions(name), seen.insert(name.lowercased()).inserted
            else { continue }
            let words = name.split(separator: " ").map { $0.lowercased() }
            if name.count >= 4, words.contains(where: { !Self.ordinary($0, isWord) }) { unusual.append(name) }
            else { ordinary.append(name) }
        }
        unusual = Array(unusual.prefix(ScreenNames.most))
        return Expected(unusual: unusual, ordinary: Array(ordinary.prefix(ScreenNames.most - unusual.count)))
    }

    /// The apps to listen for after a verb. `names` in order of preference (running apps first).
    public static func apps(_ names: [String], isWord: (String) -> Bool) -> ExpectedApps {
        var seen = Set<String>()
        var apps = ExpectedApps()
        for raw in names where seen.count < ExpectedApps.most {
            guard let name = ScreenNames.usable(raw), !Risk.mentions(name), seen.insert(name.lowercased()).inserted
            else { continue }
            let words = name.split(separator: " ").map { $0.lowercased() }
            if name.count >= 4, words.contains(where: { !ordinary($0, isWord) }) { apps.unusual.append(name) }
            else { apps.ordinary.append(name) }
        }
        return apps
    }

    /// A word list holds "note" and "share", not "Notes" or "Sharing".
    static func ordinary(_ word: String, _ isWord: (String) -> Bool) -> Bool {
        let endings = [("", ""), ("s", ""), ("es", ""), ("ies", "y"), ("ing", ""), ("ing", "e"), ("ed", ""), ("ed", "e")]
        return endings.contains { ending, stem in
            word.hasSuffix(ending) && word.count > ending.count + 2 && isWord(word.dropLast(ending.count) + stem)
        }
    }
}
