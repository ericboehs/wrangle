import Foundation

/// Compares the words of a spoken click with the names of the controls that are there by how they sound, for a name the
/// recognizer spelled as other words: “rows” for Rose, “URL” for Earl, “box and builder” for Botsun Builder. English
/// spelling rules, rough on purpose: vowels are close to each other, consonants less so.
public enum SoundMatch {
    public enum Choice: Equatable, Sendable {
        /// Exactly one name sounds like it, and no other comes near.
        case clear(String)
        /// Not sure: the names that come nearest, best first, for the agent. Empty when none does.
        case likely([String])
    }

    static let clear = 0.82
    static let near = 0.6
    /// How much better than the second the first must be.
    static let ahead = 0.12
    static let mostLikely = 4

    /// What may be said about a name: longer ones are sentences, not names.
    static let longest = 40
    static let mostWords = 4

    public static func choose(_ heard: String, among names: [String]) -> Choice {
        // What sends, deletes or approves is only ever clicked by its own words, heard as such.
        guard harmless(heard) else { return .likely([]) }
        let scored = ranked(heard, among: names)
        let likely = Choice.likely(scored.prefix(mostLikely).map(\.name))
        guard let best = scored.first, best.score >= clear,
            scored.count == 1 || best.score - scored[1].score >= ahead,
            same(heard, best.name), harmless(best.name), mayBeControl(heard, best.name)
        else { return likely }
        return .clear(best.name)
    }

    /// Neither risky nor what approves something: the user was asked about the words heard, never about the name.
    static func harmless(_ text: String) -> Bool {
        [true, false].allSatisfy { NamedTree.unsaid("", in: [text], strict: $0) == nil }
    }

    /// Nothing in them says that they are different things, however alike they sound.
    static func same(_ heard: String, _ name: String) -> Bool { numbers(heard) == numbers(name) && !opposite(heard, name) }

    /// The names that come near, best first, each once.
    static func ranked(_ heard: String, among names: [String]) -> [(name: String, score: Double)] {
        let said = asked(heard).flatMap(readings)
        var seen = Set<String>()
        return names.filter { usable($0) && seen.insert(VNCSays.normalize($0)).inserted }
            .map { (name: $0, score: score(said, $0)) }
            .filter { $0.score >= near }
            .sorted { ($0.score, $1.name) > ($1.score, $0.name) }
    }

    static func usable(_ name: String) -> Bool {
        name.count <= longest && name.contains(where: \.isLetter)
            && (1...mostWords).contains(name.split(whereSeparator: \.isWhitespace).count)
    }

    /// 1 for the same sounds, 0 for nothing alike.
    private static func score(_ said: [[Character]], _ name: String) -> Double {
        let there = readings(name)
        return said.flatMap { one in there.map { alike(one, $0) } }.max() ?? 0
    }

    /// “the rows tab” may be about Rose.
    private static func asked(_ heard: String) -> [String] {
        let short = heard.replacingOccurrences(
            of: #"(?i)^(?:the\s+)?(.+?)(?:\s+(?:tab|button|link|row|icon|menu))?$"#, with: "$1", options: .regularExpression)
        return short == heard ? [heard] : [heard, short]
    }

    // MARK: What must be the same

    private static let numerals = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
    ]
    private static let ordinals = [
        "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth",
    ]

    /// The numbers and single letters in it, in order: “Build 5” is not “Build 9”, nor “Plan A” “Plan B”.
    static func numbers(_ text: String) -> [String] {
        text.lowercased().matches(of: /\p{N}+|\p{L}+/).compactMap { match in
            let word = String(match.output)
            if let value = numerals.firstIndex(of: word) { return String(value) }
            if let value = ordinals.firstIndex(of: word) { return String(value + 1) }
            // “A”, “I” and “oh” are words too.
            return word.first!.isNumber || (word.count == 1 && !["a", "i", "o"].contains(word)) ? word : nil
        } + (text.contains(/\b(?:[Pp]lan|[Oo]ption|[Pp]art|[Gg]roup|[Tt]eam) A\b/) ? ["a"] : [])
    }

    /// One turns the other round: “lock” and “Unlock”, “select” and “Deselect”.
    static func opposite(_ a: String, _ b: String) -> Bool {
        let (a, b) = (Set(words(a)), Set(words(b)))
        let turned = { (from: Set<String>, to: Set<String>) in
            from.contains { word in ["un", "dis", "de", "non", "in", "re"].contains { to.contains($0 + word) } }
        }
        return turned(a.subtracting(b), b.subtracting(a)) || turned(b.subtracting(a), a.subtracting(b))
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    // MARK: Sounds

    private static let vowels: Set<Character> = ["I", "E", "A", "O", "U", "Y", "R", "W"]

    /// Its sounds with each short word in capitals read as a word, or by its letters.
    static func readings(_ text: String) -> [[Character]] {
        let folded = text.folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: #"['’]"#, with: "", options: .regularExpression)
        let words = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        func all(_ sound: (String) -> [Character]) -> [Character] { words.flatMap(sound) }
        let plain = all { sounds($0.lowercased()) }
        guard words.contains(where: isInitials) else { return plain.isEmpty ? [] : [plain] }
        let spelled = all { word in isInitials(word) ? word.lowercased().flatMap { Array(letters[$0] ?? "") } : sounds(word.lowercased()) }
        return [plain, spelled].filter { !$0.isEmpty }
    }

    private static func isInitials(_ word: String) -> Bool {
        (1...5).contains(word.count) && word.allSatisfy { $0.isUppercase }
    }

    private static let letters: [Character: String] = [
        "a": "E", "b": "bI", "c": "sI", "d": "dI", "e": "I", "f": "Ef", "g": "jI", "h": "Ec", "i": "Y", "j": "jE",
        "k": "kE", "l": "El", "m": "Em", "n": "En", "o": "O", "p": "pI", "q": "kU", "r": "Ar", "s": "Es", "t": "tI",
        "u": "yU", "v": "vI", "w": "dbUlU", "x": "Eks", "y": "wY", "z": "sI",
    ]

    /// Spellings in the order they are tried; `^` and `$` hold them to the start or end of a word. Vowels: I (see),
    /// E (say, bed), A (cat), O (go, law), U (too, up), Y (my), W (now) and R, a vowel with its r. Consonants: c (church), x (shoe),
    /// T (thin), j, g and the rest as written; s and z are one.
    private static let rules: [(String, String)] = [
        ("^kn", "n"), ("^wr", "r"), ("^gn", "n"), ("^ps", "s"), ("^x", "s"), ("^wh", "w"), ("^rh", "r"), ("^ghost", "gOst"),
        ("tion", "xUn"), ("sion", "xUn"), ("ture", "cR"), ("tch", "c"), ("dge", "j"), ("sch", "sk"), ("eigh", "E"), ("igh", "Y"),
        ("ough", "O"), ("augh", "O"), ("gh$", ""), ("ght", "t"), ("gh", "g"),
        ("ch", "c"), ("sh", "x"), ("th", "T"), ("ph", "f"), ("ck", "k"), ("qu", "kw"), ("q", "k"), ("ng$", "n"),
        ("ce$", "s"), ("ge$", "j"), ("se$", "s"), ("ze$", "s"), ("les$", "Uls"), ("le$", "Ul"),
        ("ci", "sI"), ("ce", "sE"), ("cy", "sI"), ("x", "ks"), ("c", "k"),
        ("eau", "O"), ("ear$", "IR"), ("eer", "IR"), ("ier", "IR"), ("ear", "R"), ("air", "ER"), ("are$", "ER"),
        ("oor", "OR"), ("ore", "OR"), ("oar", "OR"), ("or", "OR"), ("ar", "AR"),
        ("er", "R"), ("ir", "R"), ("ur", "R"), ("yr", "R"),
        ("ee", "I"), ("ea", "I"), ("ie$", "I"), ("ie", "I"), ("ei", "E"), ("ey", "I"), ("ai", "E"), ("ay", "E"),
        ("oa", "O"), ("oe", "O"), ("ow$", "O"), ("ows$", "Os"), ("ow", "W"), ("ou", "W"), ("oo", "U"), ("oy", "OI"), ("oi", "OI"),
        ("au", "O"), ("aw", "O"), ("ue", "U"), ("uil", "Il"), ("ui", "U"), ("ew", "U"),
        ("a", "A"), ("e", "E"), ("i", "I"), ("o", "O"), ("u", "U"), ("^y", "y"), ("y$", "I"), ("y", "I"),
        ("z", "s"),
    ]

    private struct Rule {
        let letters, sound: [Character]
        let starts, ends: Bool
    }

    private static let parsed = rules.map { spelling, sound in
        Rule(letters: spelling.filter { $0 != "^" && $0 != "$" }, sound: Array(sound),
             starts: spelling.hasPrefix("^"), ends: spelling.hasSuffix("$"))
    }

    static func sounds(_ word: String) -> [Character] {
        if let value = Int(word), numerals.indices.contains(value) { return sounds(numerals[value]) }
        if word == "i" { return ["Y"] }
        var word = Array(word)
        var long: Int?
        // The silent e, which makes the vowel before it long: rose, raise, mike.
        if word.count > 2, word.last == "e", !"aeiouy".contains(word[word.count - 2]), word.dropLast(2).contains(where: "aeiouy".contains) {
            long = word.count - 3
            if "cgszl".contains(word[word.count - 2]) == false { word.removeLast() }
        }
        var found: [Character] = []
        var at = 0
        while at < word.count {
            if at == long, "aiu".contains(word[at]), at == 0 || !"aeiou".contains(word[at - 1]) {
                found.append(word[at] == "a" ? "E" : word[at] == "i" ? "Y" : "U")
                at += 1
                continue
            }
            let rule = parsed.first { rule in
                let end = at + rule.letters.count
                return (!rule.starts || at == 0) && (rule.ends ? end == word.count : end <= word.count)
                    && word[at..<end].elementsEqual(rule.letters)
            }
            if let rule {
                found += rule.sound
                at += rule.letters.count
            } else {
                found.append(word[at])
                at += 1
            }
        }
        // Doubled letters are one sound.
        return found.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }

    /// Whether the words heard may stand for an app. An app's name is checked harder than a control's, as the one meant
    /// may not be installed and then a real one that sounds much alike would open: Box is as near to Books (0.93) as
    /// Cloud is to Claude, Photomator to Automator (0.91) and VS Code to Xcode (0.84). So it must begin with the same
    /// sound, or one close to it, and a name of up to four sounds must sound the same.
    /// One that is the beginning of the other was heard as a word of its own: Ghost, Blend and Calendars are other apps
    /// than Ghostty, Blender and Calendar.
    static func mayBeApp(_ heard: String, _ name: String) -> Bool {
        !otherApps.contains(words(heard).joined()) && mayBe(heard, name)
    }

    /// Whether the words heard may stand for a control. The one meant may be scrolled out of sight or missing, and Dana is
    /// not Dan, nor Erica Erik, nor Dan Smith Don Smith.
    static func mayBeControl(_ heard: String, _ name: String) -> Bool {
        func parts(_ text: String) -> [String] { text.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        return asked(heard).contains { said in
            let goesOn = readings(said).contains { one in
                readings(name).contains { one != $0 && (one.starts(with: $0) || $0.starts(with: one)) }
            }
            let (one, other) = (parts(said), parts(name))
            return !goesOn && mayBe(said, name) && (one.count != other.count || zip(one, other).allSatisfy(mayBe))
        }
    }

    private static func mayBe(_ heard: String, _ name: String) -> Bool {
        let (one, other) = (words(heard).joined(), words(name).joined())
        // Spelled longer and said the same, as “ad” and “Add”, is no other word.
        let alikeSaid = readings(heard).contains { readings(name).contains($0) }
        guard one == other || alikeSaid || !(one.hasPrefix(other) || other.hasPrefix(one)) else { return false }
        return readings(heard).contains { said in
            readings(name).contains { there in
                let begins = said[0] == there[0] || (vowels.contains(said[0]) && vowels.contains(there[0]))
                    || close.contains([said[0], there[0]])
                return begins && alike(said, there) >= (max(said.count, there.count) <= shortApp ? sameSound : clear)
            }
        }
    }

    /// Real apps that no rule tells from another by sound, as they were found: Mosaic from Music, Ghostery from
    /// Ghostty, Cloudy from Claude, Shortcut from Shortcat, Magnify from
    /// Magnifier.
    static let otherApps: Set<String> = ["mosaic", "ghostery", "cloudy", "shortcut", "magnify"]
    static let shortApp = 4
    static let sameSound = 0.95

    // MARK: How far apart

    static func alike(_ a: [Character], _ b: [Character]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var row = b.reduce(into: [0.0]) { $0.append($0.last! + drop($1)) }
        for one in a {
            var next = [row[0] + drop(one)]
            for (index, other) in b.enumerated() {
                next.append(min(row[index] + swap(one, other), row[index + 1] + drop(one), next[index] + drop(other)))
            }
            row = next
        }
        return max(0, 1 - row.last! / Double(max(a.count, b.count)))
    }

    private static func drop(_ sound: Character) -> Double {
        switch sound {
        case "h", "y", "w": 0.5
        case _ where vowels.contains(sound): 0.6
        default: 0.8
        }
    }

    /// Consonants made in the same place, or in much the same way.
    private static let close: [Set<Character>] = [
        ["t", "d"], ["p", "b"], ["k", "g"], ["f", "v"], ["m", "n"], ["c", "j"], ["c", "x"], ["s", "x"], ["T", "f"], ["T", "d"], ["T", "s"], ["T", "t"],
        ["l", "r"], ["l", "w"], ["r", "w"], ["y", "j"], ["b", "v"], ["g", "j"], ["r", "R"],
    ]
    private static let closeVowels: [Set<Character>] = [
        ["I", "E"], ["E", "A"], ["A", "O"], ["O", "U"], ["U", "A"], ["U", "R"], ["U", "E"], ["U", "I"],
        ["Y", "A"], ["Y", "E"], ["Y", "I"], ["W", "O"], ["W", "A"],
    ]
    private static let stops: Set<Character> = ["t", "d", "p", "b", "k", "g"]

    private static func swap(_ a: Character, _ b: Character) -> Double {
        if a == b { return 0 }
        let pair: Set<Character> = [a, b]
        if vowels.contains(a), vowels.contains(b) { return closeVowels.contains(pair) ? 0.3 : 0.5 }
        if close.contains(pair) { return 0.4 }
        if stops.isSuperset(of: pair) { return 0.8 }
        return 1
    }
}
