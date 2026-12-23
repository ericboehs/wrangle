import Foundation

/// One sentence as the session heard it. `started` is the instant of the first sample that was transcribed,
/// pre-roll included: nothing captured before it can be in `text`.
public struct Heard: Equatable, Sendable {
    public let text: String
    public let started, ended: ContinuousClock.Instant

    public init(_ text: String, started: ContinuousClock.Instant, ended: ContinuousClock.Instant) {
        self.text = text; self.started = started; self.ended = ended
    }

    /// Lower case, without punctuation, single spaces: what the spoken controls compare.
    public var words: String { Heard.words(text) }

    public static func words(_ text: String) -> String {
        let kept = text.lowercased().unicodeScalars.map {
            CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0) ? Character($0) : " "
        }
        return String(kept).split(separator: " ").joined(separator: " ")
    }
}

/// What a question waits for. Every one of them is answered by voice now.
public enum Ask: Equatable, Sendable {
    /// The agent's guard, before one step. The id is the agent's.
    case agent(Int)
    /// A local plan with a risky step.
    case plan(Plan)
    /// "Ask the agent?" for a sentence no local command understood.
    case offer(String, app: String)
    /// A question to one of the user's agent sessions (AgentDesk); the desk keeps it under this number.
    case desk(Int)
}

/// The voice session: ⌃⌥Space starts it, each sentence is acted on when the user stops talking, ⌃⌥Space or
/// "stop listening" ends it. Pure logic: the app does what the returned effects say.
public struct Session: Equatable, Sendable {
    public enum Work: Equatable, Sendable { case local, agent }

    public enum Phase: Equatable, Sendable {
        case idle
        /// Waiting for a sentence; nothing runs.
        case listening
        case working(Work)
        /// The agent holds at its next step: the user started speaking, or used the mouse or keyboard
        /// (`byUser`). The next sentence is a correction; one with no words resumes it.
        case held(byUser: Bool)
        /// Waiting for a spoken yes. `work`: what was running when it was asked.
        case question(Ask, shown: ContinuousClock.Instant, until: ContinuousClock.Instant, work: Work)
    }

    public enum Effect: Equatable, Sendable {
        /// Open the microphone and show the Listening HUD.
        case start
        /// Stop everything: actions, the agent, the microphone.
        case end
        /// A new request. `answering`: the agent's last reply asked something, so this is its answer.
        case act(String, answering: Bool)
        /// Stop only what is running now; the session stays.
        case stopAction
        case hold, resume, say(String)
        case answer(Ask, yes: Bool)
    }

    /// A yes must start this long after its question appeared.
    public static let arming = Duration.milliseconds(1200)
    /// Unanswered for this long: no.
    public static let answerWait = Duration.seconds(30)
    /// A yes is short: longer speech is never one.
    public static let longestYes = Duration.seconds(3)
    /// Nothing said and nothing running for this long ends the session.
    public static let idleEnd = Duration.seconds(120)
    public static let yeses: Set<String> = ["yes", "yes do it"]

    public private(set) var phase = Phase.idle
    /// The agent's last reply asked the user something.
    public private(set) var asked = false
    /// Another process has the microphone (a call): sentences are dropped meanwhile.
    public private(set) var micBusy = false
    /// The microphone removes the Mac's own sound (voice processing), or the audio comes from files. Without
    /// it a spoken yes is never accepted.
    public var echoFree = false
    private(set) var lastHeard = ContinuousClock.now

    public init(echoFree: Bool = false) { self.echoFree = echoFree }

    public var active: Bool { phase != .idle }
    /// Esc is taken only while something runs or a question is up.
    public var holdsEscape: Bool {
        switch phase {
        case .working, .held, .question: true
        case .idle, .listening: false
        }
    }
    /// Nothing runs and nothing is asked: an agent session's answer may take the panel.
    public var quiet: Bool { phase == .idle || phase == .listening }
    public var question: Ask? {
        if case let .question(ask, _, _, _) = phase { return ask }
        return nil
    }

    /// ⌃⌥Space: starts a session, or ends it from anywhere.
    public mutating func toggle(now: ContinuousClock.Instant = .now) -> Effect {
        guard phase == .idle else { self = Session(echoFree: echoFree); return .end }
        phase = .listening
        asked = false
        micBusy = false
        lastHeard = now
        return .start
    }

    public mutating func end() { self = Session(echoFree: echoFree) }

    /// The user started speaking. While the agent works it holds at its next step.
    public mutating func speechStarted(now: ContinuousClock.Instant = .now) -> Effect? {
        guard active, !micBusy else { return nil }
        lastHeard = now
        guard phase == .working(.agent) else { return nil }
        phase = .held(byUser: false)
        return .hold
    }

    /// The user moved the mouse or typed. Only the agent can be held; it waits until the user speaks.
    public mutating func userInput() -> Effect? {
        guard phase == .working(.agent) else { return nil }
        phase = .held(byUser: true)
        return .hold
    }

    /// A whole sentence. Returns what to do, in order.
    public mutating func heard(_ sentence: Heard, now: ContinuousClock.Instant = .now) -> [Effect] {
        guard active, !micBusy else { return [] }
        lastHeard = now
        let words = sentence.words
        let text = clean(sentence.text)
        if Session.isStopListening(words) { end(); return [.end] }
        switch phase {
        case .idle: return []
        case let .question(ask, shown, until, work):
            // Begun before the question was up: it cannot be about it, so it neither answers nor corrects.
            guard sentence.started >= shown else { return Session.isStop(words) ? [.stopAction] : [] }
            let yes = approves(sentence, shown: shown, until: until)
            phase = after(ask, yes: yes, work: work)
            var effects = [Effect.answer(ask, yes: yes)]
            if Session.isStop(words) { effects.append(.stopAction) }
            // Anything else on the agent's question is a no and a correction.
            else if case .agent = ask, !yes, !words.isEmpty, !["no", "nope", "no thanks", "cancel"].contains(words) {
                effects.append(.say(text))
            }
            return effects
        case .working(.agent), .held:
            if Session.isStop(words) { phase = .working(.agent); return [.stopAction] }
            let held = phase != .working(.agent)
            phase = .working(.agent)
            if text.isEmpty { return held ? [.resume] : [] }
            return [.say(text)]
        case .working(.local):
            return Session.isStop(words) ? [.stopAction] : []
        case .listening:
            guard !text.isEmpty, !Session.isStop(words) else { return [] }
            // A stray word is more likely noise than a request, unless the agent just asked something.
            guard asked || words.split(separator: " ").count > 1 else { return [] }
            let answering = asked
            asked = false
            phase = .working(.local)
            return [.act(text, answering: answering)]
        }
    }

    /// A yes: short, exactly "yes" or "yes do it", begun at least `arming` after the question appeared and before
    /// it lapsed, from a source that cannot hear the Mac itself.
    public func approves(_ sentence: Heard, shown: ContinuousClock.Instant, until: ContinuousClock.Instant) -> Bool {
        echoFree && Session.yeses.contains(sentence.words) && sentence.started - shown >= Session.arming
            && sentence.started < until && sentence.ended - sentence.started <= Session.longestYes
    }

    private func after(_ ask: Ask, yes: Bool, work: Work) -> Phase {
        switch ask {
        case .agent: .working(.agent)
        case .plan: yes ? .working(.local) : .listening
        case .offer: yes ? .working(.agent) : .listening
        case .desk: work == .agent ? .working(.agent) : .listening
        }
    }

    /// The local command did not understand: the agent takes the sentence.
    public mutating func delegate() -> Bool {
        guard phase == .working(.local) else { return false }
        phase = .working(.agent)
        return true
    }

    /// A question goes up. Only while something runs, and never over another one; otherwise it is a no at once.
    public mutating func ask(_ ask: Ask, now: ContinuousClock.Instant = .now) -> Bool {
        guard case let .working(work) = phase else { return false }
        if case .agent = ask, work != .agent { return false }
        phase = .question(ask, shown: now, until: now + Session.answerWait, work: work)
        return true
    }

    /// Esc: no to a question, otherwise it stops what runs. Nil when Esc is not the session's.
    public mutating func escape() -> Effect? {
        switch phase {
        case let .question(ask, _, _, work):
            phase = after(ask, yes: false, work: work)
            return .answer(ask, yes: false)
        case .working, .held:
            phase = .working(phase == .working(.local) ? .local : .agent)
            return .stopAction
        case .idle, .listening: return nil
        }
    }

    /// The time checks: a lapsed question is a no; two quiet minutes with nothing running end the session.
    public mutating func tick(now: ContinuousClock.Instant = .now) -> Effect? {
        switch phase {
        case let .question(ask, _, until, work) where now >= until:
            phase = after(ask, yes: false, work: work)
            return .answer(ask, yes: false)
        case .listening where now - lastHeard >= Session.idleEnd:
            end()
            return .end
        default: return nil
        }
    }

    /// What ran has ended. `reply`: the agent's answer, if it was the agent.
    public mutating func finished(reply: String? = nil, now: ContinuousClock.Instant = .now) {
        guard active else { return }
        if let reply { asked = reply.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") }
        if case .question(.desk, _, _, _) = phase { return }
        phase = .listening
        lastHeard = now
    }

    /// Another process took the microphone, or let it go. The agent holds meanwhile and goes on afterwards.
    public mutating func microphone(busy: Bool, now: ContinuousClock.Instant = .now) -> Effect? {
        guard active, busy != micBusy else { return nil }
        micBusy = busy
        lastHeard = now
        if busy, phase == .working(.agent) { phase = .held(byUser: true); return .hold }
        if !busy, phase == .held(byUser: true) { phase = .working(.agent); return .resume }
        return nil
    }

    /// "Stop" (or "cancel"): stops what runs, the session stays.
    public static func isStop(_ words: String) -> Bool {
        ["stop", "cancel", "stop it", "stop that"].contains(words)
    }

    public static func isStopListening(_ words: String) -> Bool {
        ["stop listening", "stop listening please", "please stop listening"].contains(words)
    }
}
