import Foundation

/// The same lists as the local planner, sealed at build time.
public struct EarlyDestinations: Codable, Equatable, Sendable {
    public let sites: [String: [String]]
    public let blocked, families, browsers: [String]

    public func allows(_ name: String, bundle: String) -> Bool {
        let id = bundle.lowercased()
        return !id.isEmpty && !blocked.contains(name.lowercased()) && !blocked.contains(id)
            && !families.contains(where: id.hasPrefix)
    }
}

/// A conservative prefix grammar, not a second command planner. Only a command boundary
/// can close a name: e.g. neither the silence after “Atlas” nor “Atlas Pro” closes Atlas.
public struct Opening {
    private var previous: String?
    public private(set) var possible = true
    public init() {}

    private static let veto = Set("""
        no not dont never instead unless without if when before after later tomorrow remind tell ask say type write
        search stop wait actually cancel maybe perhaps might could would should why what who how where whether really
        phone iphone mobile dictate dictation draft compose quote unquote text message send email record remember
        forget except avoid unsure possibly think doubt uncertain someday eventually postpone skip undo
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let verbs: Set<String> = ["open", "launch", "switch", "bring", "go", "in", "scroll"]

    public mutating func observe(_ text: String) -> String? {
        guard possible else { return nil }
        let lower = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = lower.hasSuffix(".") ? String(lower.dropLast()) : lower
        var words = raw.split { $0.isWhitespace || $0 == "," }.map(String.init)[...]
        guard raw.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " || $0 == "," }),
              Self.veto.isDisjoint(with: words) else { possible = false; return nil }
        while words.first == "okay" || words.first == "please" { words = words.dropFirst() }
        for prefix in [["can", "you"], ["i", "want", "you", "to"]] {
            if words.starts(with: prefix) { words = words.dropFirst(prefix.count) }
            else if prefix.starts(with: words) { previous = nil; return nil }
        }
        if words.first == "please" { words = words.dropFirst() }
        guard let verb = words.popFirst() else { previous = nil; return nil }
        guard Self.verbs.contains(verb) else {
            possible = Self.verbs.contains { $0.hasPrefix(verb) }
            previous = nil; return nil
        }
        let old = previous
        previous = nil
        switch verb {
        case "switch", "go": guard words.popFirst() == "to" else { return nil }
        case "bring": guard words.popFirst() == "up" else { return nil }
        case "scroll":
            guard let direction = words.popFirst(), ["up", "down"].contains(direction), words.popFirst() == "in" else { return nil }
        default: break
        }
        let boundaries = verb == "in" ? ["scroll"] : ["and", "then"]
        guard let end = words.firstIndex(where: boundaries.contains), end != words.startIndex else {
            if words.count > 5 { possible = false }
            return nil
        }
        let name = words[..<end].joined(separator: " ")
        guard !name.hasSuffix(" app"), !name.hasSuffix(" store"), name.count <= 41,
              !words[..<end].contains("and"), !words[..<end].contains("then") else { return nil }
        previous = name
        guard old == name else { return nil }
        possible = false
        return name
    }
}

public enum Continuation {
    /// The next utterance started within the old silence window. Never turn more
    /// words into a bare confirmation, or repeat an already performed opening.
    public static func after(_ previous: String, _ text: String) -> String {
        let words = Heard.words(text)
        if words.hasPrefix("in "), Heard.words(previous).hasPrefix("scroll ") {
            return previous.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) + " " + text
        }
        guard words.hasPrefix("and ") || words.hasPrefix("then ") else { return text }
        let rest = text.replacingOccurrences(of: #"(?i)^\s*(?:and\s+then|and|then)[,\s]+"#, with: "", options: .regularExpression)
        guard Heard.words(rest).contains(" ") else { return text }
        return rest
    }
}

extension Plan {
    public var firstOpening: (app: String?, url: String?)? {
        guard let first = try? JSONDecoder().decode([Step].self, from: Data(batch.utf8)).first,
              first.action == "open" else { return nil }
        return (first.app, first.url)
    }

    public var namedDestination: String? {
        guard let first = try? JSONDecoder().decode([Step].self, from: Data(batch.utf8)).first,
              first.action == "open" || first.action == "hide" else { return nil }
        return first.app
    }

    public var shortPause: Bool {
        guard !risky, !pastes, !Risk.mentions(request),
              let steps = try? JSONDecoder().decode([Step].self, from: Data(batch.utf8)), steps.count == 1,
              let step = steps.first else { return false }
        let words = request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.contains(where: { ",?!:;…\"“”".contains($0) }), !words.hasSuffix(".."),
              !words.contains(/\b(?:and|then|actually|the|to|in|or|but|for|with)\.?$/) else { return false }
        switch step.action {
        case "wheel":
            // A direction alone often acquires an amount or a different destination.
            // Once the wheel has moved in the wrong window there is no reliable undo.
            return !words.contains(/\bscroll (?:down|up)\.?$/)
        case "play": return step.app != nil
        case "volume", "mute", "unmute", "pause": return true
        case "open", "hide":
            // A common start of a longer drafting request. Unlike a complete switch,
            // let the rest arrive before changing either the app or the speech context.
            if words.wholeMatch(of: /(?:please )?open notes\.?/) != nil { return false }
            return step.url == nil && step.app != nil
        case "key":
            return ["ctrl+Tab", "ctrl+shift+Tab", "super+bracketleft", "super+bracketright", "super+h",
                    "super+Up", "super+Down", "super+Left", "super+Right", "super+plus", "super+minus"].contains(step.key)
        default: return false
        }
    }
}
