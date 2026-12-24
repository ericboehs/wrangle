import Foundation

/// Writes a recognizer's punctuation and spelling the way `wrangle do` reads a request. Parakeet writes sentences:
/// "Press Command-Shift-T.", "Double-click Save.", "Open GitHub dot com. Then hide Slack." Quoted text is kept as said.
public func spoken(_ transcript: String) -> String {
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

    /// A word list holds "note" and "share", not "Notes" or "Sharing".
    static func ordinary(_ word: String, _ isWord: (String) -> Bool) -> Bool {
        let endings = [("", ""), ("s", ""), ("es", ""), ("ies", "y"), ("ing", ""), ("ing", "e"), ("ed", ""), ("ed", "e")]
        return endings.contains { ending, stem in
            word.hasSuffix(ending) && word.count > ending.count + 2 && isWord(word.dropLast(ending.count) + stem)
        }
    }
}
