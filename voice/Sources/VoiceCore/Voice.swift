import Foundation

public func clean(_ transcript: String) -> String {
    var text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    if let last = text.last, ".!?".contains(last) { text.removeLast() }
    // Match quotes before separators, just as Instant does. Rewrite only whole click clauses, and never one that
    // describes ("the first link", "the button that opens the menu"): Instant leaves those to the agent.
    let which = "(?-i:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|last|[0-9]+(?:st|nd|rd|th)|ones?|top|bottom)"
    let told = #"(?:\S+\s+){0,2}(?-i:ones?|links?|buttons?|items?|results?|icons?)\s+(?-i:that|with|which|whose|saying|in|on|at|under|below|above|next|beside|near|for)\s"#
    func clause(_ part: Substring) -> String {
        String(part).replacingOccurrences(
            of: #"(?i)^(\s*)click\s+(?:on\s+)?the\s+(?!\#(which)\s|\#(told))(.+?)\s+(?:button|link|menu)(\s*)$"#,
            with: "$1click $2$3", options: .regularExpression)
    }
    var start = text.startIndex
    var result = ""
    for token in text.matches(of: /(?i)"[^"]*"|“[^”]*”|,|\b(?:then|and)\b/) {
        if token.output.hasPrefix("\"") || token.output.hasPrefix("“") { continue }
        result += clause(text[start..<token.range.lowerBound]) + token.output
        start = token.range.upperBound
    }
    return (result + clause(text[start...])).trimmingCharacters(in: .whitespacesAndNewlines)
}

// A panel holds a few lines: a long error must not cover the screen.
public func brief(_ message: String, lines: Int = 8, characters: Int = 500) -> String {
    let kept = message.split(separator: "\n", omittingEmptySubsequences: false).prefix(lines).joined(separator: "\n")
    let short = String(kept.prefix(characters))
    return short.count < message.count ? short + " …" : short
}

// What the panel asks before a risky plan or the agent runs. It names the app, settled during the preview.
/// The shortcut as a Mac writes it: ctrl+option+space is ⌃⌥Space.
public func keys(_ chord: String) -> String {
    let symbols = ["ctrl": "⌃", "control": "⌃", "option": "⌥", "alt": "⌥", "shift": "⇧", "cmd": "⌘", "command": "⌘"]
    return chord.lowercased().split(separator: "+").map { symbols[String($0)] ?? $0.capitalized }.joined()
}

// What the agent said, without the steps it reported on the way.
public func answer(_ lines: [String]) -> String {
    lines.drop(while: { $0 == "Looking…" || $0.hasPrefix("Act: ") }).joined(separator: "\n")
}

public struct Plan: Equatable, Sendable {
    struct Step: Decodable {
        let action: String
        let says, key, text, app, url, to, button, unit, menu: String?
        let count, number, seconds, points, at: Int?
        let play, enter: Bool?
        let by: Double?

        // The step in words: what the panel shows before it happens.
        var words: String {
            switch action {
            case "click":
                let verb = button == "right" ? "Right-click" : count == 2 ? "Double-click" : "Click"
                let which = number.map { $0 == -1 ? "the last " : "#\($0) " } ?? ""
                return "\(verb) \(which)“\(says ?? "")”"
            case "choose": return "Choose “\(menu ?? "")” > “\(says ?? "")”"
            case "play", "pause": return [action.capitalized, app].compactMap { $0 }.joined(separator: " ")
            case "mute", "unmute": return "\(action.capitalized) \(app ?? "the video in front")"
            case "volume":
                let change = points ?? 0
                return "YouTube volume \(change < 0 ? "down" : "up") \(change.magnitude) points"
            case "seek":
                if let at { return play == true ? "Play from the beginning" : "Seek to \(at) seconds" }
                let amount = seconds ?? 0
                return "Skip \(amount < 0 ? "back" : "forward") \(amount.magnitude) seconds"
            case "key": return "Press \(spelled(key ?? ""))"
            case "hide": return "Hide \(app ?? "")"
            case "settings": return "Open \(to ?? "") settings"
            case "undo-placement": return "Restore the last window layout"
            case "place":
                if to == "exit-fullscreen" { return "Leave full screen" }
                return to == "full" ? "Maximize the window" : "Window: \((to ?? "").replacingOccurrences(of: "-", with: " "))"
            case "address":
                guard let text else { return "Focus the address bar" }
                return "Type “\(text)” in the address bar" + (enter == true ? " and press Enter" : "")
            case "type": return "Type “\((text ?? "").replacingOccurrences(of: "\n", with: "⏎"))”"
            case "wheel":
                if to == "top" || to == "bottom" { return "Scroll to the \(to ?? "")" }
                // The same words as ScrollPhrase.words in Ruby.
                let far = switch by {
                case nil: ""
                case 0.2: " a little"
                case 0.5: " half a page"
                case 1: " one page"
                case let by?: " \(by.formatted(.number.grouping(.never).locale(Locale(identifier: "en_US")))) pages"
                }
                return "Scroll \(to ?? "")\(far)"
            case "select":
                if let unit, says == nil, let number, number != -1 { return "Select \(unit) \(number)" }
                let which = number.map { $0 == -1 ? "the last " : "#\($0) " } ?? ""
                if let to { return "Select \(which)from “\(says ?? "")” to “\(to)”" }
                return "Select " + which + [unit, says.map { "“\($0)”" }].compactMap { $0 }.joined(separator: " ")
            case "open": return "Open " + [url, app].compactMap { $0 }.joined(separator: " in ")
            default: return action
            }
        }

        private func spelled(_ combo: String) -> String {
            let names = ["super": "Command", "ctrl": "Control", "alt": "Option", "shift": "Shift",
                         "space": "Space", "BackSpace": "Delete", "Delete": "Forward Delete",
                         "Page_Down": "Page Down", "Page_Up": "Page Up", "bracketleft": "[",
                         "bracketright": "]", "plus": "+", "minus": "-"]
            return combo.split(separator: "+").map { part in
                names[String(part)] ?? (part.count == 1 ? part.uppercased() : String(part))
            }.joined(separator: "-")
        }

        var pastes: Bool {
            switch action {
            case "click", "choose": (says ?? "").lowercased().hasPrefix("paste")
            case "key":
                (key ?? "").lowercased().hasSuffix("+v") && (key ?? "").lowercased().split(separator: "+").contains("super")
            default: false
            }
        }

        /// Whether it can send what is there: Return, however it is held, or typed.
        var returns: Bool {
            switch action {
            case "address": enter == true
            case "key": (key ?? "").lowercased().split(separator: "+").last == "return"
            case "type": (text ?? "").contains(where: \.isNewline) || (text ?? "").contains("\\n")
            default: false
            }
        }

        func risky(in app: Risk.App) -> Bool {
            switch action {
            case "click": Risk.click(says ?? "", in: app)
            case "choose": app.terminal || Risk.click(menu ?? "", in: app) || Risk.click(says ?? "", in: app)
            case "key": Risk.key(key ?? "", in: app)
            case "type": Risk.typing(text ?? "", in: app)
            default: false
            }
        }
    }

    public let request, batch, app, summary: String
    /// Only after the final preview agrees with the opening, including across a confirmation.
    public var openedPID: Int32? = nil
    public var route = AgentRoute()
    /// What the user said, and the front app's bundle id.
    public let said, bundle: String
    /// A saved button's site: the Mac tool checks the front page still has it right before the press.
    public let requireSite: String?
    /// The one app to open, when that is all there is to do.
    private let appAlone: String?
    let settingsControl: String?
    /// Playback or a menu command: when it is not there, nothing was pressed and the agent may be offered.
    public let offersAgent: Bool
    public let risky: Bool
    /// A local question that can prepare one ordinary left-click, never a paste, replay or batch.
    public let preparesClick: Bool

    public func checkedPreview(_ output: String, status: Int32) -> Bool {
        status == 0 && output.utf8.elementsEqual(batch.utf8)
    }

    public static func retryPrepared(_ output: String, status: Int32) -> Bool {
        status == 5 && output == "what is under the pointer changed; nothing was clicked"
    }
    /// It pastes, so what is on the clipboard matters.
    public let pastes: Bool
    /// The first Return comes with no paste of its own before it, so one from an earlier request counts.
    private let returnsUnpasted: Bool
    /// It goes somewhere else or sends, after which an earlier paste is no longer what is in front.
    private let leaves: Bool

    /// Whether to ask first. `secret`: the clipboard is marked secret. `pasted`: an earlier request pasted.
    public func asks(secretClipboard secret: Bool, pasted: Bool) -> Bool {
        risky || (pastes && secret) || (pasted && returnsUnpasted)
    }

    /// Whether something pasted still waits to be sent once this has run.
    public func leavesPaste(_ pasted: Bool) -> Bool { pastes || (pasted && !leaves) }

    /// For `wrangle do`: only in the app that was in front for the preview, which must still be in front.
    public var arguments: [String] { [request, "--app", app, "--require-front"] }

    /// Decide before starting the accessibility read. Settings can mean the front app's own settings.
    public func checksScreenNames(installed: (String) -> Bool) -> Bool {
        if settingsControl != nil { return true }
        guard canOpenControl, let appAlone else { return false }
        return Heard.words(appAlone) == Heard.words("Settings") || !installed(appAlone)
    }

    private var canOpenControl: Bool {
        bySound && appAlone != nil && request.contains(/(?i)\bopen\s/) && ScreenNames.mayRead(app: app, bundle: bundle)
    }

    public func control(in screen: [String]) -> String? {
        if let name = settingsControl {
            return screen.contains { Heard.words($0) == Heard.words(name) } ? "click \"\(name)\"" : nil
        }
        guard canOpenControl, let appAlone, Heard.words(appAlone) != Heard.words(app),
            screen.contains(where: { Heard.words($0) == Heard.words(appAlone) }) else { return nil }
        return clickInstead
    }

    /// After a yes to exactly these reasons of the Mac tool's; without one, a lone plain click or app may go by sound.
    public func arguments(allowing reasons: [String]) -> [String] {
        let site = requireSite.map { ["--require-site", $0] } ?? []
        guard reasons.isEmpty else { return arguments + site + reasons.flatMap { ["--allow-ask", $0] } }
        return arguments + site + (bySound ? (messages ? ["--no-groups"] : []) + ["--by-sound"] : [])
    }

    /// One plain click that asks nothing, in an app whose names may be read, or one app to open or hide.
    private var bySound: Bool
    /// The label of a group may be a message there.
    private let messages: Bool

    private static let sounding = "Sounds like: "
    private static let clicked = "Heard “"

    /// The names on the screen that sound like the words of a click that was not made.
    public static func sounds(_ output: String) -> [String] {
        guard let line = output.split(separator: "\n").last(where: { $0.hasPrefix(sounding) }) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: Data(line.dropFirst(sounding.count).utf8))) ?? []
    }

    /// What the panel says when it did not work, with those names as a person reads them.
    public static func failure(_ output: String) -> String {
        let names = sounds(output)
        guard !names.isEmpty else { return output }
        let rest = output.split(separator: "\n").filter { !$0.hasPrefix(sounding) }
        return (rest + ["It sounds like " + names.map { "“\($0)”" }.joined(separator: ", ")]).joined(separator: "\n")
    }

    /// For the trace: names from the screen stay out of it.
    public static func withoutNames(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            // Listed places are indented; the others quote a name, or a word of one.
            if line.hasPrefix("  ") || line.contains("” only sounds like what was said") || line.contains("in its name also says") {
                return "names on the screen"
            }
            return line.contains(clicked) && line.contains("”, clicked “") ? "clicked by sound"
                : line.hasPrefix(sounding) || line.hasPrefix("It sounds like “") ? "sounds like names on the screen" : String(line)
        }.joined(separator: "\n")
    }

    /// The Mac tool's exit status when it asks first; it has sent nothing then.
    public static let asks: Int32 = 4

    /// The reasons on its last question line. Nil when there is none to put to the user.
    public static func reasons(_ output: String) -> [String]? {
        guard let line = output.split(separator: "\n").last(where: { $0.hasPrefix("Asks: ") }),
            let reasons = try? JSONDecoder().decode([String].self, from: Data(line.dropFirst(6).utf8)), !reasons.isEmpty
        else { return nil }
        return reasons
    }

    // What the panel says afterwards: the steps in words, unless the tool had something to add.
    public func report(_ output: String) -> String {
        let lines = output.split(separator: "\n").map { line -> Substring in
            guard let match = line.wholeMatch(of: /step \d+ scroll (?:up|down|top|bottom) ok, (.+)/) else { return line }
            switch match.1 {
            case "Already at the top", "Already at the bottom", "Could not find a safe place to scroll":
                return "\(match.1)."
            case "could not verify the top", "could not verify the bottom": return "C\(match.1.dropFirst())."
            case "but nothing moved": return "Nothing moved."
            default: return line
            }
        }
        if let heard = lines.first(where: { $0.hasPrefix(Self.clicked) }) {
            // The step's own line names the words heard; anything it adds still counts.
            let rest = lines.filter { $0 != heard && !$0.hasSuffix(" ok") }
            return (["✓ \(heard)"] + rest).joined(separator: "\n")
        }
        return lines.allSatisfy { $0.hasSuffix(" ok") } ? "✓ \(summary)" : lines.joined(separator: "\n")
    }

    /// What the Mac tool is told besides: `mouse`, to click with the mouse alone; `trace`, to say which way a click took.
    public static func clicking(mouse: Bool, trace: Bool, careful: Bool = false) -> [String: String] {
        var environment: [String: String] = [:]
        if mouse { environment["WRANGLE_DIRECT_PRESS"] = "0" }
        if trace { environment["WRANGLE_CLICK_TRACE"] = "1" }
        if careful { environment["WRANGLE_CAREFUL_CLICKS"] = "1" }
        return environment
    }

    /// The output without the lines that are only for the trace, and those.
    public static func traced(_ output: String) -> (output: String, ways: [String]) {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return (lines.filter { !$0.hasPrefix("way: ") }.joined(separator: "\n"), lines.filter { $0.hasPrefix("way: ") })
    }

    /// Whether a click was sent and nothing showed that it worked. Said again, the mouse does it.
    public static func unproven(_ output: String) -> Bool {
        output.split(separator: "\n").contains {
            $0.hasSuffix(", but nothing on the screen changed") || $0.hasSuffix(", but the list does not show it as selected")
        }
    }

    /// The same steps in the same app, in whatever words.
    public func repeats(_ last: Plan?) -> Bool { last.map { $0.batch == batch && $0.app == app } ?? false }

    /// `wrangle do` exits with this when its first click found its words nowhere, or in several places: nothing was sent.
    public static let unfound: Int32 = 7

    /// And with this when no app has the name it was to open: nothing was opened or sent.
    public static let noApp: Int32 = 8

    /// For then: the same name as a click on the screen, as “go to billing” may mean a link there. Nil when it can only
    /// have been an app, or when there was more to do.
    public var clickInstead: String? {
        guard let appAlone, request.range(of: #"\b(launch|start|no)\b"#, options: [.regularExpression, .caseInsensitive]) == nil,
              !appAlone.contains(where: { "\"“”".contains($0) }) else { return nil }
        return "click \"\(appAlone)\""
    }

    /// The plan for that click. It keeps the user's words and where they were said: if nothing has the name, both go to
    /// the agent, and where they were said decides which model may get them.
    public func clicking(_ request: String, batch: String) throws -> Plan {
        var click = try Plan(request: request, batch: batch, app: app, bundle: bundle, said: said)
        click.route = route
        click.screenFallback = true
        // Only a standalone spoken opening, never a continuation, correction or a confirmed click.
        click.bySound = bySound && said == self.request && request == clickInstead && !click.risky && !click.pastes
            && ScreenNames.mayRead(app: app, bundle: bundle) && Self.command(self.request).contains(/^(?:open|go to)\s/)
        return click
    }

    public private(set) var screenFallback = false
    public var spokenClick = false
    public var windowTarget: String?
    public var searchesOtherWindows: Bool {
        guard said == request, requireSite == nil, let steps = try? JSONDecoder().decode([Step].self, from: Data(batch.utf8)),
              steps.count == 1, let step = steps.first else { return false }
        return step.action == "click" && step.says != nil && step.button == nil && step.count == nil && step.number == nil
    }

    // A leading “okay” is a filler, not the name of an approval button. Keep the
    // original words for preview and execution, and check the entire remaining command.
    static func command(_ request: String) -> String {
        request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: Replay.leadIn, with: "", options: .regularExpression)
    }

    /// A question is still waiting. Only an explicit, self-contained command can interrupt it.
    public func interruptsAnswer(sites: [String: [String]]) -> Bool {
        guard let steps = try? JSONDecoder().decode([Step].self, from: Data(batch.utf8)), steps.count == 1,
              let step = steps.first else { return false }
        let words = Self.command(request)
        guard !words.contains(/\b(?:first|second|third|last|other|that|this) one\b|\b(?:and then|then|instead of)\b/) else { return false }
        // What the question was about, not a name on the screen.
        guard !words.contains(/^(?:please )?(?:(?:(?:double|right)[ -])?click(?: on)?|press|hit|play|pause|open|launch|start|focus|(?:switch|go) to)\s+(?:it|that|this|them|these|those|both|all|either|neither)\b/)
        else { return false }
        switch step.action {
        case "open":
            guard words.contains(/^(?:please )?(?:open|launch|start|focus|switch to|go to)\s/) else { return false }
            if let url = step.url {
                guard let host = URL(string: url)?.host?.lowercased() else { return false }
                return sites.values.contains { $0.contains(host) }
            }
            return step.app != nil
        case "click": return words.contains(/^(?:please )?(?:(?:double|right)[ -])?click\s/) && step.says != nil
        case "wheel": return words.contains(/^(?:please )?scroll\b/)
        case "key": return words.contains(/^(?:please )?(?:press|hit|command|control|option|shift|escape|return|tab)\b/)
        case "play", "pause": return words.contains(/^(?:please )?(?:play|pause)\b/)
        default: return false
        }
    }

    /// Whether a run that ended so goes to the agent, which can see the screen, instead of being shown as not done.
    public static func handsOver(_ status: Int32, direct: Bool) -> Bool { direct && status == unfound }

    /// `bundle`: the front app's bundle id, which stays the same in every language.
    /// `said`: the user's own words, when `request` was made from them.
    public init(request: String, batch: String, app: String, bundle: String = "", said: String? = nil,
                requireSite: String? = nil) throws {
        let steps = try JSONDecoder().decode([Step].self, from: Data(batch.utf8))
        guard !steps.isEmpty, !app.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        self.request = request
        self.said = said ?? request
        self.bundle = bundle
        self.requireSite = requireSite.flatMap { $0.isEmpty ? nil : $0 }
        self.batch = batch
        self.app = app
        summary = steps.map(\.words).joined(separator: "\n")
        // Only a player or menu command can report that nothing was there and nothing pressed.
        offersAgent = ["play", "pause", "seek", "mute", "unmute", "volume", "choose"].contains(steps[0].action)
        var front = Risk.App(name: app, bundle: bundle)
        if front.terminal, FollowUp.digitChord(Heard.words(request)), steps.first?.key?.hasPrefix("super+") != true {
            throw Refusal("Only Command and a digit can be spoken as a shortcut in a terminal.")
        }
        var risky = false, pasting = false, unpasted = false
        for step in steps {
            // What follows an open happens in the app it opens; an address goes to a browser.
            if step.action == "open" { front = Risk.App(name: step.app ?? "browser") }
            if step.risky(in: front) { risky = true }
            // A terminal runs what is pasted into it, and Return after a paste sends what nobody read out.
            if step.pastes, front.terminal { risky = true }
            if step.returns, pasting { risky = true }
            if step.returns, !pasting { unpasted = true }
            if step.pastes { pasting = true }
        }
        self.risky = risky
        messages = ScreenNames.hasMessages(app: app, bundle: bundle)
        let only = steps.count == 1 ? steps[0] : nil
        preparesClick = risky && !pasting && said == nil && requireSite == nil && only?.action == "click" &&
            only?.says?.isEmpty == false && only?.button == nil && only?.count == nil && only?.number == nil
        let lone = only?.app != nil && only?.url == nil && ["open", "hide"].contains(only?.action)
        appAlone = lone && only?.action == "open" ? only?.app : nil
        // Only these spoken aliases overlap common in-app controls. Never guess them by sound.
        if only?.action == "settings", said == nil, requireSite == nil,
           let match = Self.command(request).wholeMatch(of: /(?:open|go to) (?:the )?((?:security|notification|password) settings)[.?!]?/),
           ScreenNames.mayRead(app: app, bundle: bundle) {
            settingsControl = String(match.1)
        } else { settingsControl = nil }
        // A generated click starts literal. Only clicking(_:batch:) can opt a missed spoken opening back in.
        let placement = steps.count == 2 && steps[0].action == "open" && steps[0].app != nil && steps[0].url == nil && steps[1].action == "place"
        bySound = said == nil && ((lone || placement) && !risky && !Risk.mentions(Self.command(request)) || only?.action == "click" && only?.button == nil && only?.count == nil && only?.number == nil
            && !risky && !pasting && ScreenNames.mayRead(app: app, bundle: bundle))
        pastes = pasting
        returnsUnpasted = unpasted
        leaves = steps.contains { ["open", "click", "choose", "hide"].contains($0.action) || $0.returns }
    }
}
/// The shortcut that says yes, held only while a question is up: two modifiers and a letter, so no typing hits it,
/// and nothing that apps and window managers commonly use. Never the session's own shortcut.
public func yesChord(besides chord: String) -> String {
    keys(chord).sorted() == keys("ctrl+option+y").sorted() ? "ctrl+option+cmd+y" : "ctrl+option+y"
}

/// Under the HUD in a session: how to go on.
public enum Hint {
    /// Below a question, only when a spoken yes would not count; its two keys stand there anyway. `spoken`: something
    /// listens.
    public static func question(spoken: Bool, sound: Sound = .quiet) -> String {
        guard spoken, case let .playing(app) = sound else { return "" }
        let name = app == "a call" ? "A call" : Talk.program(app)
        return "\(name) is playing sound, so a spoken yes does not count."
    }
    /// During a call, with a question up.
    public static let pausedQuestion = "Not listening during the call, so use the keys."

    /// A yes that did not count: begun too soon, or not just "yes".
    public static let again = "Not counted yet: say just “yes” again."
    public static let clickAgain = "Not counted yet: click Yes again."
    /// A yes that did not count, as the Mac itself may have said it.
    public static func refused(_ sound: Sound) -> String {
        let why = if case let .playing(app) = sound { "\(Talk.program(app)) was playing sound" } else { "the Mac may have been playing sound" }
        return "Your yes did not count: \(why)."
    }
    /// During a call nothing is heard, so only keys work.
    public static func paused(_ chord: String, esc: Bool) -> String {
        "Not listening meanwhile. \(esc ? "Esc stops it, " : "")\(keys(chord)) ends listening."
    }
}

/// One line from `wrangle agent --protocol`. Only `ask` ever becomes a question, and its words are the guard's;
/// the model's words arrive only inside `step` and `done`, which the panel marks as the agent's.
public enum AgentMessage: Equatable, Sendable {
    case step(String), ask(id: Int, question: String, detail: String), failed(String), other(String)
    /// `ran` and `end` are kept as raw JSON so replay-check gets the very steps Ruby reported.
    case done(String, ran: RawJSON? = nil, end: RawJSON? = nil, replayed: Bool = false, repaired: Bool = false)
    /// Why an act step did not work, for the trace alone.
    case problem(String)
    case ready(Int), received
    case model(String), unavailable(String)
    /// Marks to show the user, drawn by the app below its panel; never a question, never text of the panel's.
    /// `avoid`: the lines of text on the screen, which no label covers.
    case draw([Mark], avoid: [CGRect] = [])

    /// With the number of the request the line is about, as the app gave it.
    public static func addressed(_ line: String) -> (request: Int?, message: AgentMessage) {
        struct Wire: Decodable { let request: Int? }
        return ((try? JSONDecoder().decode(Wire.self, from: Data(line.utf8)))?.request, AgentMessage(line))
    }

    public init(_ line: String) {
        struct Wire: Decodable {
            let type: String
            let text, question, detail: String?
            let id: Int?
            let ran, end: RawJSON?
            let replayed, repaired: Bool?
        }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: Data(line.utf8)) else { self = .other(line); return }
        switch wire.type {
        case "ready": self = wire.id.map(Self.ready) ?? .other(line)
        case "received": self = .received
        case "model": self = .model(wire.text ?? "")
        case "unavailable": self = .unavailable(wire.text ?? "")
        case "step": self = .step(wire.text ?? "")
        case "ask":
            guard let id = wire.id, let question = wire.question else { self = .other(line); return }
            self = .ask(id: id, question: question, detail: wire.detail ?? "")
        case "done":
            self = .done(wire.text ?? "", ran: wire.ran, end: wire.end,
                         replayed: wire.replayed ?? false, repaired: wire.repaired ?? false)
        case "problem": self = .problem(wire.text ?? "")
        case "failed": self = .failed(wire.text ?? "")
        case "draw":
            let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            let boxes = (object?["avoid"] as? [Any] ?? []).prefix(400).compactMap { box -> CGRect? in
                let list = box as? [Any] ?? []
                let numbers = list.compactMap { $0 as? NSNumber }.map(\.doubleValue)
                guard numbers.count == list.count else { return nil }
                guard numbers.count == 4, numbers.allSatisfy(\.isFinite) else { return nil }
                return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
            }
            self = .draw(Drawing.marks(object?["marks"] as? [[String: Any]] ?? []), avoid: boxes)
        default: self = .other(line)
        }
    }
}

/// What the app writes to `wrangle agent --protocol`, one JSON object a line.
public enum AgentReply: Equatable, Sendable {
    case answer(Int, yes: Bool), allowThenHold(Int), hold, resume, stop
    case withdraw(request: Int, id: Int)
    case aside(request: Int, id: Int), changed(request: Int, id: Int, action: String?)
    case remark(request: Int, text: String, route: AgentRoute, directed: Bool, fallback: Bool = false)
    /// `app`: the bundle id of the app in front when the user began to speak, where the agent may act from then on.
    case say(String, app: String = "", route: AgentRoute = AgentRoute())
    /// A new request in the session's agent, in the app that is in front now. Everything the agent says about it
    /// carries its number.
    /// `sounds`: names on the screen that sound like the words of a click that were not there.
    case request(Int, String, app: String, sounds: [String] = [], route: AgentRoute = AgentRoute())
    case think(String, app: String, route: AgentRoute = AgentRoute())
    /// A saved routine to run in the session's agent, without pi, in the app in front now.
    case replay(Int, name: String, app: String, routine: ReplayRoutine, agent: Bool = true)

    public var line: String {
        let object: [String: Any] = switch self {
        case let .answer(id, yes): ["type": "answer", "id": id, "yes": yes]
        case let .say(text, app, route): route.fields.merging(["type": "say", "text": text]) { $1 }.merging(app.isEmpty ? [:] : ["app": app]) { $1 }
        case let .allowThenHold(id): ["type": "answer", "id": id, "yes": true, "holdAfter": true]
        case let .withdraw(request, id): ["type": "withdraw", "request": request, "id": id]
        case let .aside(request, id): ["type": "aside", "request": request, "id": id]
        case let .changed(request, id, action): ["type": "changed", "request": request, "id": id, "action": action ?? NSNull() as Any]
        case let .remark(request, text, route, directed, fallback):
            route.fields.merging(["type": "remark", "request": request, "text": text, "directed": directed,
                                  "app": route.origins.last?.bundle ?? "", "fallback": fallback]) { $1 }
        case .hold: ["type": "hold"]
        case .resume: ["type": "resume"]
        case .stop: ["type": "stop"]
        case let .think(text, app, route): route.fields.merging(["type": "think", "text": text, "app": app]) { $1 }
        case let .request(id, text, app, sounds, route):
            route.fields.merging(["type": "request", "id": id, "text": text, "app": app]) { $1 }
                .merging(sounds.isEmpty ? [:] : ["sounds": sounds]) { $1 }
        case let .replay(id, name, app, routine, agent):
            ["type": "replay", "id": id, "name": name, "app": app, "routine": routine.any]
                .merging(agent ? [:] : ["agent": false]) { $1 }
        }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}

/// The app's long-running jobs, kept apart: the agent's run is never replaced by a correction's job, so a stop
/// always reaches both.
@MainActor
public final class Jobs {
    public var work: Task<Void, Never>?
    public var agent: Task<Void, Never>?

    public init() {}

    /// Starts `body` as the work. Cancelled before its first moment, it never begins.
    public func start(_ body: @escaping @MainActor () async -> Void) {
        work = Task {
            guard !Task.isCancelled else { return }
            await body()
        }
    }

    public func cancel() {
        work?.cancel()
        agent?.cancel()
    }
}

/// What a finished agent run shows. Only stdout carries protocol lines; stderr is shown as plain text when the
/// run ended without a message of its own, and is never parsed.
public func agentOutcome(ended: (text: String, status: Int32)?, stderr: String, steps: [String]) -> (String, Int32?) {
    if let ended { return (ended.text, ended.status) }
    let said = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
    return (said.isEmpty ? steps.joined(separator: "\n") : said, nil)
}
