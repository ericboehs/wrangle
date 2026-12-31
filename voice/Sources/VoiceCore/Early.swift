import Foundation

extension Session {
    /// The agent process outlives its work. Only an outstanding request or draft matters.
    public func earlyDecline(request: Bool, thinking: Bool, muted: Bool, checked: Bool, dry: Bool) -> String? {
        if asked || question != nil { return "question" }
        if holding != nil { return "agent held" }
        if phase != .listening { return "not listening" }
        if request { return "agent request" }
        if thinking { return "thinking ahead" }
        if micBusy || muted || !checked { return "microphone unavailable" }
        if dry { return "dry run" }
        if device.waiting || device.label != nil { return "device active" }
        return nil
    }
}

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
    private let names, sites: Set<String>

    public init(names: [String], sites: [String] = []) {
        self.sites = Set(sites.map { $0.lowercased() })
        self.names = self.sites.union(names.map { $0.lowercased() })
    }

    func longerName(than name: String) -> Bool {
        names.contains { $0 != name && $0.hasPrefix(name) }
    }

    private static let veto = Set("""
        no not dont never instead unless without if before after later tomorrow
        stop wait actually cancel maybe perhaps might could would should why what who how where whether really
        phone iphone mobile dictate dictation quote unquote
        forget except avoid unsure possibly think doubt uncertain someday eventually postpone skip undo
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let work: Set<String> = ["remind", "tell", "ask", "say", "type", "write", "search", "draft", "compose"]
    private static let verbs: Set<String> = ["open", "launch", "switch", "bring", "go", "in", "scroll"]

    public mutating func observe(_ text: String) -> String? {
        guard possible else { return nil }
        let lower = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let polite = lower.contains(/^(?:okay[, ]+|please[, ]+)*can you\s/)
        let raw = lower.hasSuffix(".") || (polite && lower.hasSuffix("?")) ? String(lower.dropLast()) : lower
        var words = raw.split { $0.isWhitespace || $0 == "," }.map(String.init)[...]
        // After “and ask” or “then write”, words like “what” and “tomorrow” can be
        // the content of the next task, not a qualification on the opening.
        let task = words.indices.first { index in
            index > words.startIndex && Self.work.contains(words[index]) && ["and", "then"].contains(words[index - 1])
        }
        guard raw.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " || $0 == "," }),
              Self.veto.isDisjoint(with: words[..<(task ?? words.endIndex)]),
              Set(["phone", "iphone", "mobile", "stop", "cancel", "wait", "actually"]).isDisjoint(with: words)
        else { possible = false; return nil }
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
        // Match the longest exact name. A partial next word may still be part of a longer name.
        let phrase = words.joined(separator: " ")
        guard !names.contains(where: { $0.hasPrefix(phrase) }) else { return nil }
        guard let name = names.filter({ phrase.hasPrefix($0 + " ") }).max(by: { $0.count < $1.count }) else {
            if words.count > 5 { possible = false }
            return nil
        }
        let tail = words.dropFirst(name.split(separator: " ").count)
        // A readiness clause qualifies the *next* step, not the opening. Wait for
        // the whole clause; any other conditional still vetoes this utterance.
        let conditions = words[..<(task ?? words.endIndex)].indices.filter { ["when", "once"].contains(words[$0]) }
        if let index = conditions.first {
            guard conditions.count == 1, tail.starts(with: ["and", "then"]), index == tail.startIndex + 2 else {
                possible = false; return nil
            }
            let clause = words[(index + 1)...]
            let allowed = ["there", "open", "ready"].map { ["it", "is", $0] }
            guard allowed.contains(where: { clause.starts(with: $0) }) else {
                possible = allowed.contains { $0.starts(with: clause) }
                return nil
            }
        }
        // “Open Notes on the left” must capture the original front app before either window changes.
        let boundaries = sites.contains(name) ? ["and", "then"] : ["and", "then", "so", "scroll", "up", "down"]
        guard let next = tail.first, boundaries.contains(next), !name.hasSuffix(" app"),
              !name.hasSuffix(" store"), name.count <= 41 else { return nil }
        previous = name
        // Until the next verb, “open A and …” may still be a side-by-side layout.
        if verb == "open", next == "and", !sites.contains(name) {
            guard let action = tail.dropFirst().first,
                  Self.work.contains(action) || ["then", "scroll", "click", "press", "go", "open"].contains(action) else { return nil }
        }
        guard old == name else { return nil }
        possible = false
        return name
    }
}

extension Opening {
    public static func agrees(_ request: String, with name: String) -> Bool {
        let words = Heard.words(request)
        guard let match = words.wholeMatch(of: /(?:i want you to )?(?:open|launch|switch to|bring up|go to) (.+?) (?:and|then) .+/) else { return false }
        return match.1 == name
    }
}

public enum Continuation {
    /// The next utterance started within the old silence window. Never turn more
    /// words into a bare confirmation, or repeat an already performed opening.
    public static func after(_ previous: String, _ text: String) -> String {
        let words = Heard.words(text)
        if Session.isStop(words) { return text }
        let first = Heard.words(previous)
        let joined = previous.trimmingCharacters(in: CharacterSet(charactersIn: ".?! ")) + " " + text
        if first.hasPrefix("scroll ") {
            if words.hasPrefix("in ") { return joined }
            if ["scroll down", "scroll up"].contains(first), ["one page", "a page", "1 page"].contains(words) {
                return first + " one page"
            }
            if ["to the bottom", "to the top", "to bottom", "to top"].contains(words) { return "scroll " + words }
            if ["scroll down", "scroll up"].contains(first),
               words.wholeMatch(of: /(?:just )?a (?:little(?: bit)?|bit)(?: more)?/) != nil { return first + " a little" }
        }
        guard !words.contains(/^(?:no |and |then )*(?:stop|cancel|wait|never mind|nevermind|leave it|delete it|send it)\b/) else { return text }
        if first.contains(/^(?:okay |now |hey |please |can you |i want you to )*(?:open|switch to|launch|go to|bring up)\s/) {
            guard words.contains(" "), !["and yes", "and no", "then yes", "then no"].contains(words) else { return text }
            return joined
        }
        guard words.hasPrefix("and ") || words.hasPrefix("then ") else { return text }
        let rest = text.replacingOccurrences(of: #"(?i)^\s*(?:and\s+then|and|then)[,\s]+"#, with: "", options: .regularExpression)
        guard Heard.words(rest).contains(" ") else { return text }
        return rest
    }

    public static func remainder(_ text: String, after previous: String) -> String? {
        let prefix = previous.trimmingCharacters(in: CharacterSet(charactersIn: ".?! ")) + " "
        guard text.hasPrefix(prefix) else { return nil }
        let tail = String(text.dropFirst(prefix.count))
        guard !Heard.words(tail).hasPrefix("no ") else { return nil }
        return tail.replacing(/^(?i:and then|and|then)[,\s]+/, with: "")
    }
}

/// Sources of spoken words constrain model choice, never the apps the agent may act in.
public struct AgentRoute: Sendable, Equatable {
    public var origins: [ReplayEnd]
    public var opened = false

    public init(_ origins: [ReplayEnd] = []) { self.origins = origins }

    var fields: [String: Any] {
        var fields = [String: Any]()
        if !origins.isEmpty { fields["origins"] = origins.map { ["app": $0.app, "bundle": $0.bundle, "site": $0.site] } }
        if opened { fields["opened"] = true }
        return fields
    }
}

/// Validated local destinations only. Model rules still apply to any agent request.
public struct PauseRules: Decodable, Sendable {
    let links, pages: [String: String]
}

extension Plan {
    public var settingsPage: String? {
        guard let steps = try? JSONDecoder().decode([Step].self, from: Data(batch.utf8)),
              steps.count == 1, steps.first?.action == "settings" else { return nil }
        return steps.first?.to
    }

    public func completedOpening(app: String, bundle: String, browsers: [String]) -> Bool {
        guard shortPause else { return false }
        if settingsPage != nil { return bundle == "com.apple.systempreferences" }
        if firstOpening?.url != nil { return browsers.contains(bundle.lowercased()) }
        return firstOpening?.app?.lowercased() == app.lowercased()
    }

    /// Do not let normalization hide a correction or let a placement count as a bare opening.
    public func pauseName(_ heard: String, names: Opening, sites: [String: [String]], rules: PauseRules) -> String? {
        func command(_ words: String) -> String { Self.command(words).replacing(/[.?!]$/, with: "") }
        let words = command(heard)
        guard words == command(request), Self.complete(words), shortPause,
              let match = words.wholeMatch(of: /(?:i want you to )?(open|launch|switch to|go to|bring up) (.+)/),
              let steps = try? JSONDecoder().decode([Step].self, from: Data(batch.utf8)),
              steps.count == 1, let step = steps.first else { return nil }
        let spoken = String(match.2)
        var name = spoken
        if step.action == "settings", let page = step.to {
            name = spoken.replacing(/^the\s/, with: "")
            guard name.hasSuffix(" settings"), rules.pages[String(name.dropLast(9))] == page else { return nil }
        } else if let url = step.url, step.app == nil {
            let host = spoken.replacing(" dot ", with: ".")
            let address = url == "https://" + host && host.utf8.count <= 253 &&
                host.wholeMatch(of: /(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}/) != nil
            guard address || rules.links[spoken] == url, URL(string: url)?.scheme == "https" else { return nil }
        } else if let app = step.app?.lowercased(), step.url == nil {
            guard spoken == app || spoken == app + " app" || spoken == "the " + app + " app",
                  app != "settings", !app.hasSuffix(" store") else { return nil }
            name = app
        } else { return nil }
        guard !names.longerName(than: name), !rules.links.keys.contains(where: { $0 != name && $0.hasPrefix(name) }),
              !rules.pages.keys.contains(where: { $0 + " settings" != name && ($0 + " settings").hasPrefix(name) })
        else { return nil }
        return name
    }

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

    /// Check both the transcript and the local request: normalization can remove a correction.
    public static func complete(_ text: String) -> Bool {
        var words = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = words.last, ".?!".contains(last) { words.removeLast() }
        words = words.replacing(/^(?:(?:okay|now|hey),?\s+)+/, with: "")
        return !words.isEmpty && !words.contains(where: { ",?!:;…\"“”".contains($0) })
            && !words.contains(/\.(?:\.|\s|$)|\b(?:no|not|don['’]?t|never|instead|and|then|actually|or|but|wait|cancel|stop)\b/)
            && !words.contains(/\b(?:the|to|in|for|with)$/)
    }

    /// End at sustained quiet, never on the first pause. Don't rely on a normalized request alone.
    public func shortScroll(_ heard: String) -> Bool {
        func words(_ text: String) -> String {
            text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines).replacing(/\.$/, with: "")
        }
        let command = words(heard)
        guard command == words(request), !risky, !pastes, Self.complete(heard),
              let steps = try? JSONDecoder().decode([Step].self, from: Data(batch.utf8)),
              steps.count == 1, let step = steps.first, step.action == "wheel", step.app == nil,
              let direction = step.to else { return false }
        switch direction {
        case "up", "down":
            return (step.by == nil && command == "scroll \(direction)")
                || (step.by == 0.2 && command == "scroll \(direction) a bit")
        case "top", "bottom": return step.by == nil && command == "scroll to the \(direction)"
        default: return false
        }
    }

    public var shortPause: Bool {
        guard !risky, !pastes, !Risk.mentions(Self.command(request)), Self.complete(request),
              let steps = try? JSONDecoder().decode([Step].self, from: Data(batch.utf8)),
              let step = steps.first else { return false }
        if steps.count == 2 {
            return step.action == "open" && step.app != nil && step.url == nil && steps[1].action == "place"
                && steps[1].to?.isEmpty == false
        }
        guard steps.count == 1 else { return false }
        if step.action == "settings" { return step.to?.isEmpty == false && settingsControl == nil }
        guard step.action == "open" else { return false }
        guard let address = step.url else { return step.app?.isEmpty == false }
        // A query can still grow after a long hesitation.
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased()),
              url.host != nil, url.path != "/search" else { return false }
        return true
    }
}
