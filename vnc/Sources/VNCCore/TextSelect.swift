import CoreGraphics
import Foundation

/// Text a `select` step names: words on the screen, from some words to others, or a word, sentence or paragraph by
/// its number or by words in it. Pure: where it is in a text, and in the lines read off the screen.
public struct TextSelection: Equatable, Sendable {
    public enum Unit: String, Sendable { case word, sentence, paragraph }

    public enum Found: Equatable, Sendable {
        case range(NSRange)
        /// Several places read so: nothing is guessed.
        case ambiguous(Int)
        case none
    }

    public var says: String?
    public var to: String?
    public var unit: Unit?
    /// 1 is the first; -1 the last. Nil: there must be just one.
    public var number: Int?

    public init(says: String? = nil, to: String? = nil, unit: Unit? = nil, number: Int? = nil) {
        (self.says, self.to, self.unit, self.number) = (says, to, unit, number)
    }

    /// The fields of a step, or nil when they do not say what to select.
    public init?(fields: [String: Any]) {
        guard Set(fields.keys).isSubset(of: ["action", "says", "to", "unit", "number", "wait"]) else { return nil }
        for key in ["says", "to"] where fields[key] != nil {
            guard let text = fields[key] as? String, !TextSelection.tokens(text).isEmpty, text.count <= 2000 else { return nil }
        }
        says = fields["says"] as? String
        to = fields["to"] as? String
        if let name = fields["unit"] {
            guard let known = (name as? String).flatMap(Unit.init) else { return nil }
            unit = known
        }
        if let value = fields["number"] {
            guard let count = value as? Int, count == -1 || (1...999).contains(count) else { return nil }
            number = count
        }
        // Words, or a unit with its number; from … to … takes no unit.
        guard says != nil || (unit != nil && number != nil && to == nil), to == nil || (says != nil && unit == nil)
        else { return nil }
    }

    /// The step in words, for the line about it.
    public var words: String {
        let which = number.map { $0 == -1 ? "last " : "#\($0) " } ?? ""
        let said = says.map { VNCBatchReport.quotedText($0) }
        if let to, let said { return "\(which)from \(said) to \(VNCBatchReport.quotedText(to))" }
        guard let unit else { return which + (said ?? "") }
        return which + unit.rawValue + (said.map { " with \($0)" } ?? "")
    }

    private static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Whole words, in any case, with any white space between them; straight and curly quotes are the same.
    static func occurrences(of query: String, in text: String) -> [NSRange] {
        let words = tokens(query).map { word in
            NSRegularExpression.escapedPattern(for: word)
                .replacingOccurrences(of: "['’‘]", with: "['’‘]", options: .regularExpression)
                .replacingOccurrences(of: "[\"“”]", with: "[\"“”]", options: .regularExpression)
        }
        guard !words.isEmpty, let pattern = try? NSRegularExpression(
            pattern: #"(?<![\p{L}\p{N}])"# + words.joined(separator: #"\s+"#) + #"(?![\p{L}\p{N}])"#,
            options: .caseInsensitive)
        else { return [] }
        return pattern.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map(\.range)
    }

    static func units(_ unit: Unit, in text: String) -> [NSRange] {
        let options: NSString.EnumerationOptions = switch unit {
        case .word: .byWords
        case .sentence: .bySentences
        case .paragraph: .byParagraphs
        }
        let whole = text as NSString
        var found: [NSRange] = []
        whole.enumerateSubstrings(in: NSRange(location: 0, length: whole.length), options: [options, .substringNotRequired]) {
            _, range, _, _ in
            // Without the white space around it; an empty paragraph is none.
            var (start, end) = (range.location, range.location + range.length)
            let blank = { (at: Int) in
                Unicode.Scalar(whole.character(at: at)).map(CharacterSet.whitespacesAndNewlines.contains) ?? false
            }
            while start < end, blank(start) { start += 1 }
            while end > start, blank(end - 1) { end -= 1 }
            if end > start { found.append(NSRange(location: start, length: end - start)) }
        }
        return found
    }

    private func pick(_ found: [NSRange]) -> Found {
        guard !found.isEmpty else { return .none }
        guard let number else { return found.count == 1 ? .range(found[0]) : .ambiguous(found.count) }
        let index = number == -1 ? found.count - 1 : number - 1
        return found.indices.contains(index) ? .range(found[index]) : .none
    }

    public func range(in text: String) -> Found {
        if let unit {
            let all = TextSelection.units(unit, in: text)
            guard let says else { return pick(all) }
            let said = TextSelection.occurrences(of: says, in: text)
            return pick(all.filter { unit in said.contains { NSIntersectionRange($0, unit).length > 0 } })
        }
        guard let says else { return .none }
        let starts = TextSelection.occurrences(of: says, in: text)
        guard let to else { return pick(starts) }
        guard case .range(let start) = pick(starts) else { return pick(starts) }
        let from = start.location + start.length
        guard let end = TextSelection.occurrences(of: to, in: text).first(where: { $0.location >= from }) else { return .none }
        return .range(NSRange(location: start.location, length: end.location + end.length - start.location))
    }

    /// Whether the text now selected is the one meant. Outer punctuation does not count: the screen reads "budget."
    /// where "budget" was said.
    public func matches(selected: String) -> Bool {
        let plain = { (text: String) in
            TextSelection.tokens(text.lowercased().replacing(/[’‘]/, with: "'").replacing(/[“”]/, with: "\""))
                .joined(separator: " ").trimmingCharacters(in: .punctuationCharacters)
        }
        guard unit == nil, let says else { return false }
        let now = plain(selected)
        guard let to else { return now == plain(says) }
        return now.hasPrefix(plain(says)) && now.hasSuffix(plain(to)) && now.count >= plain(says).count + plain(to).count
    }

    public enum OnScreen: Equatable, Sendable {
        /// Just inside the first and the last word, in pixels.
        case points(from: CGPoint, to: CGPoint)
        case ambiguous(Int)
        case none
    }

    /// Where to press for text no accessibility gives: before the first word and after the last.
    public func onScreen(_ lines: [OCRLine]) -> OnScreen {
        guard unit == nil, let says else { return .none }
        let starts = TextSelection.places(says, in: lines)
        guard !starts.isEmpty else { return .none }
        let start: VNCSaysMatch
        if let number {
            let index = number == -1 ? starts.count - 1 : number - 1
            guard starts.indices.contains(index) else { return .none }
            start = starts[index]
        } else {
            guard starts.count == 1 else { return .ambiguous(starts.count) }
            start = starts[0]
        }
        var end = start
        if let to {
            let after = TextSelection.places(to, in: lines).filter { place in
                place.centerY > start.y + start.h || (place.x >= start.x + start.w && abs(place.centerY - start.centerY) < start.h)
            }
            // The nearest one below or to the right; the lines come in no promised order.
            let row = max(1, start.h / 2)
            guard let first = after.min(by: { ($0.centerY / row, $0.x) < ($1.centerY / row, $1.x) }) else { return .none }
            end = first
        }
        return .points(from: CGPoint(x: start.x + 1, y: start.centerY), to: CGPoint(x: end.x + end.w - 1, y: end.centerY))
    }

    /// As said, or else without the punctuation around each word.
    static func places(_ query: String, in lines: [OCRLine]) -> [VNCSaysMatch] {
        let found = VNCSays.matches(query: query, in: lines)
        guard found.isEmpty else { return found }
        return VNCSays.matches(query: bare(query), in: lines.map(bare))
    }

    static func bare(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func bare(_ line: OCRLine) -> OCRLine {
        var line = line
        line.text = bare(line.text)
        line.words = line.words.compactMap { word in
            var word = word
            word.text = bare(word.text)
            return word.text.isEmpty ? nil : word
        }
        return line
    }
}

/// Command-C, -X and -V, which the agent may press when the user asked for it.
public enum ClipboardKey: Equatable, Sendable {
    case copy, cut, paste

    public init?(_ keysyms: [UInt32]) {
        guard keysyms.contains(Keysyms.meta), !keysyms.contains(Keysyms.control), let last = keysyms.last else { return nil }
        let plain = keysyms.count == 2
        switch last {
        case 0x63 where plain: self = .copy
        case 0x78 where plain: self = .cut
        // Shift and Option paste without the style.
        case 0x76, 0x56: self = .paste
        default: return nil
        }
    }

    /// By the first word of a menu item: "Paste…" and "Paste and Match Style" paste as well.
    public init?(menuItem title: String) {
        switch title.lowercased().split(whereSeparator: { !$0.isLetter }).first {
        case "copy": self = .copy
        case "cut": self = .cut
        case "paste": self = .paste
        default: return nil
        }
    }

    /// What password managers mark a copied secret with. Only the kinds on the clipboard are read, never what it holds.
    public static func concealed(_ types: [String]) -> Bool {
        types.contains { ["org.nspasteboard.concealedtype", "com.agilebits.onepassword"].contains($0.lowercased()) }
    }

    /// `change`: the clipboard's own count, so a yes holds for this very content and no later one.
    public static func secretReason(_ types: [String], change: Int) -> String? {
        concealed(types)
            ? "the clipboard holds something marked secret, such as a password, and the agent sees what is pasted (#\(change))" : nil
    }
}

extension FocusGuard {
    /// Where a press may put the cursor to select text: on text, never on a control that does something when clicked.
    /// `roles`: the element under the pointer first, then what it is in. Nothing readable refuses.
    /// `pressable`: something there or around it can be pressed, or would not say.
    public static func selectableText(_ roles: [String], pressable: Bool = false) -> Bool {
        if pressable { return false }
        guard let hit = roles.first else { return false }
        let text: Set<String> = ["AXStaticText", "AXHeading", "AXWebArea", "AXGroup", "AXTextArea", "AXTextField", "AXParagraph"]
        let never = controlRoles.union(["AXMenu", "AXMenuBar", "AXTabGroup", "AXToolbar", "AXRow", "AXCell"])
        return text.contains(hit) && !roles.contains(where: never.contains)
    }
}
