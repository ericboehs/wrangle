import CoreFoundation
import Foundation

/// JSON kept exactly as it came, so the app can hand steps and ends back to Ruby without reading them.
public enum RawJSON: Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([RawJSON]), object([String: RawJSON])

    public init(any: Any) {
        switch any {
        case is NSNull: self = .null
        case let number as NSNumber:
            self = CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .number(number.doubleValue)
        case let string as String: self = .string(string)
        case let array as [Any]: self = .array(array.map(RawJSON.init(any:)))
        case let object as [String: Any]: self = .object(object.mapValues(RawJSON.init(any:)))
        default: self = .null
        }
    }

    public var any: Any {
        switch self {
        case .null: NSNull()
        case let .bool(value): value
        case let .number(value): value
        case let .string(value): value
        case let .array(value): value.map(\.any)
        case let .object(value): value.mapValues(\.any)
        }
    }

    public subscript(key: String) -> RawJSON? {
        if case let .object(object) = self { return object[key] }
        return nil
    }

    public var stringValue: String? { if case let .string(value) = self { value } else { nil } }
    public var boolValue: Bool? { if case let .bool(value) = self { value } else { nil } }
    public var numberValue: Double? { if case let .number(value) = self { value } else { nil } }
    public var arrayValue: [RawJSON]? { if case let .array(value) = self { value } else { nil } }
    public var objectValue: [String: RawJSON]? { if case let .object(value) = self { value } else { nil } }
    var isAbsent: Bool { if case .null = self { true } else { false } }
}

extension RawJSON: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([RawJSON].self) { self = .array(value) }
        else if let value = try? container.decode([String: RawJSON].self) { self = .object(value) }
        else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not JSON") }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }
}

public struct ReplayStep: Codable, Equatable, Sendable {
    public let step: RawJSON
    public let app, bundle, site: String

    public init(step: RawJSON, app: String, bundle: String, site: String) {
        self.step = step; self.app = app; self.bundle = bundle; self.site = site
    }
}

public struct ReplayEnd: Codable, Equatable, Sendable {
    public let app, bundle, site: String

    public init(app: String, bundle: String, site: String) {
        self.app = app; self.bundle = bundle; self.site = site
    }
}

public struct ReplayRoutine: Codable, Equatable, Sendable {
    public let name, request: String
    public let steps: [ReplayStep]
    public let end: ReplayEnd

    public init(name: String, request: String, steps: [ReplayStep], end: ReplayEnd) {
        self.name = name; self.request = request; self.steps = steps; self.end = end
    }

    public var any: Any {
        ["name": name, "request": request,
         "steps": steps.map { ["step": $0.step.any, "app": $0.app, "bundle": $0.bundle, "site": $0.site] },
         "end": ["app": end.app, "bundle": end.bundle, "site": end.site]]
    }
}

/// One name for a button on one site, in one app.
public struct ButtonName: Codable, Equatable, Sendable {
    public let words, label, bundle, site: String

    public init(words: String, label: String, bundle: String, site: String) {
        self.words = words; self.label = label; self.bundle = bundle; self.site = site
    }
}

public struct LastGood: Equatable, Sendable {
    public let request: String
    public let ran, end: RawJSON

    public init(request: String, ran: RawJSON, end: RawJSON) {
        self.request = request; self.ran = ran; self.end = end
    }
}

/// The card a yes is bound to. A late or repeated yes can only ever save the card that was shown.
public struct ReplayCard: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case routine(ReplayRoutine, lines: [String], leftOut: [String])
        case button(ButtonName)
    }

    public let id: Int
    public let name, words, more: String
    public let kind: Kind

    public init(id: Int, name: String, words: String, more: String, kind: Kind) {
        self.id = id; self.name = name; self.words = words; self.more = more; self.kind = kind
    }
}

public struct ReplayCheck: Equatable, Sendable {
    public let routine: ReplayRoutine
    public let card: [String]
    public let leftOut: [String]

    public init(routine: ReplayRoutine, card: [String], leftOut: [String]) {
        self.routine = routine; self.card = card; self.leftOut = leftOut
    }
}

public struct ReplayFailure: LocalizedError, Equatable, Sendable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

/// What can be remembered from the last request that finished well.
public struct ReplayMemory: Equatable, Sendable {
    public private(set) var that: LastGood?
    public private(set) var repairedName: String?
    public private(set) var buttonCandidate: ButtonName?

    public init() {}

    /// A newer request makes the old "that" unusable, except for the sentence asking to remember it.
    public mutating func requestStarted(remember: Bool) {
        if !remember { clear() }
    }

    public mutating func failed() { clear() }
    public mutating func ended() { clear() }
    public mutating func usedRemember() { clear() }

    public mutating func finished(_ good: LastGood) { that = good }
    public mutating func repaired(_ name: String) { repairedName = name }
    public mutating func foundButton(_ button: ButtonName) { buttonCandidate = button }

    private mutating func clear() {
        that = nil
        repairedName = nil
        buttonCandidate = nil
    }
}

/// Phrases, names, matching and the words for buttons. Pure, so the rules can be tested without the app.
public enum Replay {
    public enum Command: Equatable, Sendable {
        case rememberAs(String), remember, list, show(String), forget(String)
    }

    public enum Route: Equatable, Sendable {
        case command(Command), replay(ReplayRoutine), button(ButtonName), usual
    }

    /// Same list as Browsers in VNCCore and AgentGuard::BROWSERS in Ruby (keep them together).
    public static let browsers: Set<String> = [
        "com.apple.safari", "com.apple.safaritechnologypreview", "com.google.chrome", "org.chromium.chromium",
        "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.browser", "company.thebrowser.browser",
        "company.thebrowser.dia", "com.vivaldi.vivaldi", "com.operasoftware.opera", "com.kagi.kagimacos",
        "app.zen-browser.zen",
    ]

    static let leadIn = #"^(?:(?:please|hey|ok|okay|alright|all right|so|now|wrangle|um+|uh+|hm+|hmm+|mhm+|mm+|er+|ah+|oh+|yeah|can you|could you|would you|will you|thank you|thanks|you re welcome|awesome|perfect)\b[,.!]?\s*)+"#

    /// Case, punctuation, "please" and the lead-ins people start a spoken request with.
    public static func normalized(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "’", with: "'")
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        s = trimPunctuation(s)
        s = s.replacingOccurrences(of: leadIn, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #",?\s+please$"#, with: "", options: .regularExpression)
        return trimPunctuation(s).trimmingCharacters(in: .whitespaces)
    }

    private static func trimPunctuation(_ text: String) -> String {
        var scalars = Array(text.unicodeScalars)
        func punctuation(_ scalar: Unicode.Scalar) -> Bool {
            CharacterSet.punctuationCharacters.contains(scalar) || CharacterSet.symbols.contains(scalar)
        }
        while let first = scalars.first, punctuation(first) { scalars.removeFirst() }
        while let last = scalars.last, punctuation(last) { scalars.removeLast() }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func allowedWords(_ text: String) -> String {
        let kept = text.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "'" ? Character(scalar) : " "
        }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// A name as it is kept and compared: lower case, single spaces, letters, digits and apostrophes.
    public static func nameKey(_ raw: String) -> String {
        allowedWords(raw.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func sentenceKey(_ text: String) -> String { allowedWords(normalized(text)) }

    /// A name counts only as the whole sentence, after the usual clean-up.
    public static func matches(_ name: String, _ sentence: String) -> Bool {
        let wanted = sentenceKey(name)
        return !wanted.isEmpty && wanted == sentenceKey(sentence)
    }

    public static func match(_ sentence: String, in names: [String]) -> String? {
        names.first { matches($0, sentence) }
    }

    public static func command(_ text: String, knows: (String) -> Bool) -> Command? {
        let s = normalized(text)
        if let found = s.wholeMatch(of: /remember (?:that|this) as (.+)/) {
            let name = nameKey(String(found.output.1))
            return name.isEmpty ? nil : .rememberAs(name)
        }
        if s == "remember that" { return .remember }
        if s == "what do you remember" { return .list }
        if let found = s.wholeMatch(of: /show (.+)/) {
            let name = nameKey(String(found.output.1))
            return !name.isEmpty && knows(name) ? .show(name) : nil
        }
        if let found = s.wholeMatch(of: /forget (.+)/) {
            let name = nameKey(String(found.output.1))
            return !name.isEmpty && knows(name) ? .forget(name) : nil
        }
        return nil
    }

    static let reservedNames: Set<String> = [
        "yes", "yes do it", "no", "nope", "no thanks", "stop", "cancel", "stop listening", "wait", "hold on",
        "hold it", "hang on", "continue", "resume", "pause", "play", "ok", "okay", "alright", "yeah", "sure",
        "do it", "go ahead", "never mind", "forget it", "what", "huh", "why not", "remember that", "remember this",
        "what do you remember",
    ]

    /// Why a name cannot be used, or nil. Swift refuses the session's own words; Ruby refuses the rest.
    public static func nameProblem(_ raw: String) -> String? {
        let name = nameKey(raw)
        guard !name.isEmpty else { return "A name cannot be empty." }
        let check = allowedWords(normalized(raw))
        let words = Heard.words(check.isEmpty ? name : check)
        if reservedNames.contains(name) || reservedNames.contains(check)
            || Session.isYes(words) || Session.isNo(words) || Session.isStop(words)
            || Session.isStopListening(words) || Session.isWait(words) || Session.holdsAgent(words)
            || Session.stops(words) || Session.filler(words) {
            return "That name is one Wrangle uses itself. Choose another."
        }
        return nil
    }

    public static func route(_ text: String, kept: Kept, bundle: String = "", site: String = "") -> Route {
        if let command = command(text, knows: { kept.routine(named: $0) != nil }) { return .command(command) }
        if let routine = kept.routine(named: text) { return .replay(routine) }
        if let button = button(for: text, bundle: bundle, site: site, in: kept.buttons) { return .button(button) }
        return .usual
    }

    public static func clickTarget(_ request: String) -> String? {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let found = text.wholeMatch(of: /(?i)click(?:\s+on)?\s+(.+)/) else { return nil }
        var target = String(found.output.1).trimmingCharacters(in: .whitespacesAndNewlines)
        if target.count >= 2,
           (target.hasPrefix("\"") && target.hasSuffix("\"")) || (target.hasPrefix("“") && target.hasSuffix("”")) {
            target = String(target.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return target.isEmpty ? nil : target
    }

    static func targetKey(_ target: String) -> String { nameKey(target) }

    public static func siteKey(_ site: String) -> String {
        var s = site.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("www.") { s.removeFirst(4) }
        while s.hasSuffix(".") { s.removeLast() }
        return s
    }

    public static func isBrowser(_ bundle: String) -> Bool { browsers.contains(bundle.lowercased()) }

    public static func button(for request: String, bundle: String, site: String, in buttons: [ButtonName]) -> ButtonName? {
        guard let target = clickTarget(request) else { return nil }
        let wanted = targetKey(target), b = bundle.lowercased(), s = siteKey(site)
        return buttons.first { button in
            targetKey(button.words) == wanted && button.bundle.lowercased() == b && siteKey(button.site) == s
                && (!isBrowser(b) || (!s.isEmpty && !siteKey(button.site).isEmpty))
        }
    }

    public static func sameButton(_ one: ButtonName, _ other: ButtonName) -> Bool {
        targetKey(one.words) == targetKey(other.words) && one.bundle.lowercased() == other.bundle.lowercased()
            && siteKey(one.site) == siteKey(other.site)
    }

    /// One successful, unnumbered, left click with another name, after the click he asked for went to the agent.
    public static func buttonCandidate(asked: String, ran: RawJSON) -> ButtonName? {
        guard let list = ran.arrayValue else { return nil }
        let clicks = list.compactMap(\.objectValue).filter { $0["step"]?["action"]?.stringValue == "click" }
        guard clicks.count == 1, let entry = clicks.first, let step = entry["step"]?.objectValue,
              step["number"].map({ $0.isAbsent }) ?? true,
              step["button"].map({ $0.isAbsent || $0.stringValue == "left" }) ?? true,
              step["count"].map({ $0.isAbsent || $0.numberValue == 1 }) ?? true,
              let label = step["says"]?.stringValue, !label.isEmpty,
              let site = entry["site"]?.stringValue else { return nil }
        let bundle = entry["bundle"]?.stringValue ?? ""
        let words = targetKey(asked)
        guard !words.isEmpty, targetKey(label) != words else { return nil }
        if isBrowser(bundle) && siteKey(site).isEmpty { return nil }
        return ButtonName(words: nameKey(asked), label: label, bundle: bundle, site: site)
    }

    public static func clickRequest(label: String) -> String {
        if label.contains("\"") { return "click “\(label.replacingOccurrences(of: "”", with: "\""))”" }
        return "click \"\(label)\""
    }

    public static func buttonPlan(_ button: ButtonName, app: String, said: String? = nil) throws -> Plan {
        let data = try JSONSerialization.data(withJSONObject: [["action": "click", "says": button.label, "wait": 0.2]],
                                              options: [.sortedKeys])
        return try Plan(request: clickRequest(label: button.label), batch: String(decoding: data, as: UTF8.self),
                        app: app, bundle: button.bundle, said: said)
    }

    public static func parseCheck(_ output: String) -> Result<ReplayCheck, ReplayFailure> {
        struct Out: Decodable {
            let routine: ReplayRoutine?
            let card: [String]?
            let left_out: [String]?
            let error: String?
        }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8), let out = try? JSONDecoder().decode(Out.self, from: data) else {
            return .failure(ReplayFailure("Could not read what replay-check said."))
        }
        if let error = out.error, !error.isEmpty { return .failure(ReplayFailure(error)) }
        guard let routine = out.routine, let card = out.card else {
            return .failure(ReplayFailure("Could not read what replay-check said."))
        }
        return .success(ReplayCheck(routine: routine, card: card, leftOut: out.left_out ?? []))
    }

    static func approvedAddress(_ step: RawJSON) -> Bool {
        guard step["action"]?.stringValue == "open", let text = step["url"]?.stringValue,
              !text.contains("?"), !text.contains("#"), let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host != nil, url.user == nil, url.password == nil else { return false }
        return true
    }

    public static func makeCard(_ result: ReplayCheck, id: Int) -> Result<ReplayCard, ReplayFailure> {
        var detail = result.card
        if !result.leftOut.isEmpty { detail.append("Left out: " + result.leftOut.joined(separator: "; ")) }
        if result.routine.steps.contains(where: { approvedAddress($0.step) }) {
            detail.append("An address on the card opens without asking.")
        }
        let words = "Remember “\(result.routine.name)”?"
        let more = detail.joined(separator: "\n")
        guard brief(words, lines: 8, characters: 500) == words, brief(more, lines: 8, characters: 500) == more else {
            return .failure(ReplayFailure("That is too long to show whole, so it was not saved."))
        }
        return .success(ReplayCard(id: id, name: result.routine.name, words: words, more: more,
                                   kind: .routine(result.routine, lines: result.card, leftOut: result.leftOut)))
    }

    public static func makeButtonCard(_ button: ButtonName, id: Int) -> Result<ReplayCard, ReplayFailure> {
        let label = Agents.visible(button.label)
        let place = siteKey(button.site).isEmpty ? button.bundle : siteKey(button.site)
        let words = "Remember “\(button.words)”?"
        let more = "Click “\(button.words)” will click “\(label)”" + (place.isEmpty ? "." : " on \(place).")
        guard brief(words, lines: 8, characters: 500) == words, brief(more, lines: 8, characters: 500) == more else {
            return .failure(ReplayFailure("That is too long to show whole, so it was not saved."))
        }
        return .success(ReplayCard(id: id, name: button.words, words: words, more: more, kind: .button(button)))
    }

    public static let saveNewWayHint = "Say “remember that” to save the new way."

    public static func buttonHint(_ words: String) -> String {
        "Say “remember that” and “\(words)” will work here at once."
    }

    public static func listText(_ kept: Kept) -> String {
        let names = kept.routines.map(\.name) + kept.buttons.map { "click “\($0.words)”" }
        return names.isEmpty ? "Nothing is saved yet." : names.joined(separator: "\n")
    }

    static func stepWords(_ step: RawJSON) -> String {
        if let data = try? JSONEncoder().encode(step), let decoded = try? JSONDecoder().decode(Plan.Step.self, from: data) {
            return decoded.words
        }
        return step["action"]?.stringValue ?? "Step"
    }

    public static func showText(_ routine: ReplayRoutine) -> String {
        let lines = routine.steps.map { stepWords($0.step) }
        return "“\(routine.name)”\n" + lines.joined(separator: "\n")
    }

    static func host(_ address: String) -> String {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host else { return "" }
        return host.lowercased()
    }

    static func changed(step index: Int, lines: [String]) -> Bool {
        let prefix = "step \(index + 1) "
        guard let line = lines.first(where: { $0.hasPrefix(prefix) }) else { return true }
        return !line.contains("nothing on the screen changed") && !line.contains("does not show it as selected")
    }

    /// The steps a local plan ran, as RAN entries, for "remember that".
    public static func lastGood(from plan: Plan, output: String, beforeSite: String, end: ReplayEnd) -> LastGood {
        let steps = (try? JSONDecoder().decode([RawJSON].self, from: Data(plan.batch.utf8))) ?? []
        let lines = output.split(separator: "\n").map(String.init)
        var site = beforeSite.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var app = plan.app, bundle = plan.bundle
        var ran = [RawJSON]()
        for (index, step) in steps.enumerated() {
            let action = step["action"]?.stringValue ?? ""
            let stepSite: String
            if action == "open" {
                stepSite = ""
                if let opened = step["app"]?.stringValue {
                    app = opened
                    bundle = opened == plan.app ? plan.bundle : ""
                } else {
                    site = step["url"]?.stringValue.map(host) ?? ""
                }
            } else {
                stepSite = site
            }
            ran.append(.object([
                "step": step, "app": .string(app), "bundle": .string(bundle), "site": .string(stepSite),
                "said": .bool(true), "changed": .bool(changed(step: index, lines: lines)),
            ]))
        }
        return LastGood(request: plan.request, ran: .array(ran),
                        end: .object(["app": .string(end.app), "bundle": .string(end.bundle), "site": .string(end.site)]))
    }
}
