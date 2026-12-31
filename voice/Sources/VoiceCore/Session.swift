import Foundation

/// One sentence as the session heard it. `started` is the instant of the first sample that was transcribed,
/// pre-roll included: nothing captured before it can be in `text`. `speech` is when the detector heard speech.
public struct Heard: Equatable, Sendable {
    public let text: String
    /// Only for a joined opening cut at a short pause, never inferred from the words alone.
    public var following: String?
    public var route = AgentRoute()
    public let started, speech, ended: ContinuousClock.Instant

    public init(_ text: String, started: ContinuousClock.Instant, speech: ContinuousClock.Instant? = nil,
                ended: ContinuousClock.Instant) {
        self.text = text; self.started = started; self.speech = speech ?? started; self.ended = ended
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
    /// The Mac tool met something only it could see, such as a system dialog: its reasons, each allowed by a yes.
    case waive(Plan, [String])
    /// "Ask the agent?" for a sentence no local command understood.
    case offer(String, app: String, route: AgentRoute = AgentRoute())
    /// A question to one of the user's agent sessions (AgentDesk); the desk keeps it under this number.
    case desk(Int)
    /// One yes or no to save exactly the card shown.
    case save(ReplayCard)
    /// One yes or no to move the saved steps aside and start empty.
    case forgetEverything
}

/// The voice session: ⌃⌥Space starts it, each sentence is acted on when the user stops talking, ⌃⌥Space or
/// "stop listening" ends it. Pure logic: the app does what the returned effects say, in order.
public struct Session: Equatable, Sendable {
    public enum Work: Equatable, Sendable { case local, agent }

    public enum Phase: Equatable, Sendable {
        case idle
        /// Waiting for a sentence; nothing runs.
        case listening
        case working(Work)
        /// Told to stop; what ran has not exited yet.
        case stopping(Work)
        /// Waiting for a spoken yes. `work`: what was running when it was asked.
        case question(Ask, shown: ContinuousClock.Instant, until: ContinuousClock.Instant, work: Work)
    }

    /// Why the agent waits at its next step. Each reason is kept, and ends, on its own.
    public enum Hold: Equatable, Sendable {
        /// Another app has the microphone; ends with the call.
        case call
        /// The user used the mouse or keyboard, or said "wait"; ends when they say something (else).
        case user
        /// The user is speaking; ends when the sentence is known.
        case speech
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
        case follow(String, FollowUp)
        case answer(Ask, yes: Bool)
        /// An explicit Yes for this step, with a call or speech hold on what follows.
        case allowThenHold(Int)
        /// A yes that does not count, begun too soon or not just "yes": the question stays, say so.
        case sayAgain
        /// A yes that does not count because the Mac was playing sound, or may have been: it could have come from
        /// there. The question is put again from now on, say so.
        case refused(Sound)
        /// A sentence that was waiting its turn will not run: say so.
        case skipped(String)
        case device(DeviceReply)
    }

    /// A yes must start this long after its question appeared.
    public static let arming = Duration.milliseconds(1200)
    /// Unanswered for this long: no.
    public static let answerWait = Duration.seconds(30)
    /// A yes is short: longer speech is never one.
    public static let longestYes = Duration.seconds(3)
    /// Nothing said and nothing running for this long ends the session.
    public static let idleEnd = Duration.seconds(120)
    /// Words begun this soon after it still count.
    static let lateStart = Duration.seconds(2)
    public static let yeses: Set<String> = ["yes", "yes do it"]

    public private(set) var phase = Phase.idle
    public internal(set) var device = Device()
    /// The agent's last reply asked the user something.
    public private(set) var asked = false
    /// When it did: a “yeah” begun before that is no answer to it.
    private var askedAt = ContinuousClock.Instant.now
    private var reminded: ContinuousClock.Instant?

    private mutating func remind(at now: ContinuousClock.Instant) -> [Effect] {
        reminded = now
        return [.sayAgain]
    }
    /// Another process has the microphone (a call): nothing is heard meanwhile.
    public private(set) var micBusy = false
    /// Said while a local command ran: runs next.
    public private(set) var queued: String?
    public private(set) var queuedRoute = AgentRoute()
    /// The audio comes from files (test build), which cannot hear the Mac. Otherwise a spoken yes counts only
    /// while the Mac plays nothing.
    public var echoFree = false
    /// Sentences begun and not yet known. The ear returns them in order.
    private var speaking = [ContinuousClock.Instant]()
    private var userPaused = false
    /// The agent has this request, so it can be held; and what it was last told.
    private var agentReady = false
    private var agentHeld = false
    private var following = 0
    private var switched = false
    private var scroll: String?
    private var scrollBundle = ""
    private var scrollUntil = ContinuousClock.Instant.now
    private var nameUntil: ContinuousClock.Instant?

    public mutating func scrolled(_ plan: Plan, bundle: String) {
        scroll = plan.lastScroll
        scrollBundle = bundle
        scrollUntil = .now + .seconds(10)
    }

    private func repeatedScroll(_ words: String, bundle: String, now: ContinuousClock.Instant) -> String? {
        guard let scroll, now < scrollUntil, scrollBundle == bundle else { return nil }
        let direction = scroll.hasPrefix("scroll up") ? "up" : "down"
        switch words {
        case "more", "some more", "scroll some more", "keep scrolling", "scroll \(direction) some more": return scroll
        case "a bit more": return "scroll \(direction) a little"
        default: return nil
        }
    }
    private(set) var lastHeard = ContinuousClock.now

    public init(echoFree: Bool = false) { self.echoFree = echoFree }

    public var active: Bool { phase != .idle }
    /// Esc is taken only while something runs or a question is up.
    public var holdsEscape: Bool {
        switch phase {
        case .working, .stopping, .question: true
        case .idle, .listening: false
        }
    }
    /// Nothing runs and nothing is asked: an agent session's answer may take the panel.
    public var quiet: Bool { phase == .idle || phase == .listening }
    var agentInvolved: Bool {
        if case .question(_, _, _, .agent) = phase { return true }
        return phase == .working(.agent)
    }
    public var question: Ask? {
        if case let .question(ask, _, _, _) = phase { return ask }
        return nil
    }
    /// Why the working agent waits, if it does.
    public var holding: Hold? { phase == .working(.agent) ? reason : nil }
    private var reason: Hold? { micBusy ? .call : userPaused || switched ? .user : speaking.isEmpty && following == 0 ? nil : .speech }

    public mutating func followed(switchedApp: Bool = false, corrected: Bool = false, directed: Bool = false) -> [Effect] {
        guard following > 0 else { return [] }
        following -= 1
        if switchedApp { switched = true }
        if directed || corrected { switched = false }
        if corrected { agentHeld = false }
        return sync()
    }

    /// Tells the agent to hold or go on, whenever the reasons and what it was told differ. Every change ends here.
    private mutating func sync() -> [Effect] {
        guard phase == .working(.agent), agentReady, (reason != nil) != agentHeld else { return [] }
        agentHeld.toggle()
        return [agentHeld ? .hold : .resume]
    }

    /// ⌃⌥Space: starts a session, or ends it from anywhere.
    public mutating func toggle(now: ContinuousClock.Instant = .now) -> Effect {
        let starts = phase == .idle
        end()
        guard starts else { return .end }
        phase = .listening
        lastHeard = now
        return .start
    }

    public mutating func end() { self = Session(echoFree: echoFree) }

    /// The user started speaking. While the agent works it holds at its next step.
    public mutating func speechStarted(now: ContinuousClock.Instant = .now) -> [Effect] {
        guard active, !micBusy else { return [] }
        // Don't reset the idle clock until we know what was said.
        speaking.append(now)
        return sync()
    }

    /// Nobody speaks, and nothing holds.
    var free: Bool { reason == nil }

    mutating func heardSetting(_ now: ContinuousClock.Instant) -> [Effect] {
        if !speaking.isEmpty { speaking.removeFirst() }
        lastHeard = now
        return sync()
    }

    /// The user moved the mouse or typed. Only the agent can be held; it waits until the user says something.
    public mutating func userInput() -> [Effect] {
        guard phase == .working(.agent) else { return [] }
        userPaused = true
        return sync()
    }

    /// A whole sentence. Returns what to do, in order. `sound`: what the Mac played from when the question that is
    /// up appeared until the sentence ended.
    public mutating func heard(_ sentence: Heard, sound: Sound = .unknown, device reply: DeviceReply? = nil,
                               followUps: Bool = false, now: ContinuousClock.Instant = .now) -> [Effect] {
        guard active, !micBusy else { return [] }
        if !speaking.isEmpty { speaking.removeFirst() }
        // Strip an explicit Mac address for commands, never for deciding whether a yes counts.
        let request = reply?.mac == true ? reply?.request : nil
        let words = request.map(Heard.words) ?? sentence.words
        if Session.isStopListening(words) { end(); return [.end] }
        // Leave both kinds of answer alone. Otherwise release only the hold for speech, not a user's pause.
        if question == nil, !asked || sentence.speech < askedAt, Session.filler(words) { return sync() }
        lastHeard = now
        device.received(reply, for: sentence, agent: agentInvolved)
        // Not an answer, queued work or a correction. Release only the hold for this speech.
        if let reply, request == nil { return sync() + [.device(reply)] }
        var text = clean(request ?? sentence.text)
        let suffix = nameUntil.map { now < $0 } == true && ["tab", "chat", "window"].contains(words)
        nameUntil = words.contains(/\bgo to .+$/) ? now + .seconds(5) : nil
        if suffix, !asked, phase == .working(.agent) || phase == .working(.local) { return sync() }
        if phase == .listening, !asked,
           let repeatText = repeatedScroll(words, bundle: sentence.route.origins.last?.bundle ?? "", now: now) {
            text = repeatText
        }
        scroll = nil
        switch phase {
        case .idle: return []
        case let .question(ask, shown, until, work):
            return answered(sentence, text: text, ask: ask, shown: shown, until: until, work: work, sound: sound, now: now)
        case .working(.agent):
            if Session.stops(words) { return stop(.agent) }
            // "Wait" keeps the agent held until the next sentence.
            userPaused = Session.holdsAgent(words)
            if userPaused { return sync() }
            // A yes to a question that is gone is never passed on as a correction.
            guard !Session.isYes(words) else { return sync() }
            if followUps && !asked {
                let kind = FollowUp(text)
                if kind == .agent || kind == .correction || kind == .control { switched = false }
                if following > 0 || (kind != .control && kind != .correction) {
                    following += 1
                    return sync() + [.follow(text, kind)]
                }
            }
            // A correction ends the agent's hold; it is held again if something else still asks for it.
            agentHeld = false
            return [.say(text)] + sync()
        case .working(.local):
            if Session.stops(words) { return stop(.local) }
            // The agent may take this request over: then it is held.
            if !words.isEmpty { userPaused = Session.isWait(words) }
            return queue(text, words, sentence.route)
        case .stopping:
            if Session.stops(words) { queued = nil; return [] }
            return queue(text, words, sentence.route)
        case .listening:
            // Nothing should be running; if an agent is after all, it stops.
            if Session.isStop(words) { return [.stopAction] }
            // A stray word is more likely noise than a request, unless the agent just asked something.
            guard !text.isEmpty, !Session.isWait(words), asked || Session.request(Heard.words(text)) else { return [] }
            return [act(text, answering: asked)]
        }
    }

    private mutating func answered(_ sentence: Heard, text: String, ask: Ask, shown: ContinuousClock.Instant,
                                   until: ContinuousClock.Instant, work: Work, sound: Sound,
                                   now: ContinuousClock.Instant) -> [Effect] {
        let words = sentence.words
        if Session.stops(words) {
            queued = nil
            // Only the agent still runs behind its question.
            phase = work == .agent ? .stopping(.agent) : .listening
            return [.answer(ask, yes: false), .stopAction]
        }
        guard !words.isEmpty else { return [] }
        // "Wait" is no answer: the question stays, and if it lapses the agent is still held.
        userPaused = work == .agent ? Session.holdsAgent(words) : Session.isWait(words)
        if userPaused { return [] }
        if approves(sentence, shown: shown, until: until) {
            if echoFree || sound == .quiet { return resolve(ask, yes: true, work: work) }
            // As if it had only appeared now: the next yes needs the quiet, and the wait, from here on.
            phase = .question(ask, shown: now, until: until, work: work)
            return [.refused(sound)]
        }
        // Too soon, or not just "yes": it allows nothing, but it is no "no" either.
        if Session.leansYes(words) { return remind(at: now) }
        // Reading the reminder back is not a correction. Never extend the question's deadline.
        if let reminded, now - reminded < .seconds(10),
           words.wholeMatch(of: /what|huh|why not|not counted(?: yet)?(?: say (?:just )?yes again)?|(?:say (?:just )?|just )yes again/) != nil {
            return remind(at: now)
        }
        // Begun before the question was up: it cannot be about it, so it neither answers nor corrects.
        guard sentence.speech >= shown else { return work == .local ? queue(text, words, sentence.route) : [] }
        let corrects = !Session.leansYes(words) && !Session.isNo(words)
        var effects = resolve(ask, yes: false, work: work)
        if case .agent = ask, corrects {
            agentHeld = false
            effects.append(.say(text))
            effects += sync()
        }
        return effects
    }

    /// The question's answer; what else holds the agent is told first, so no step slips in between.
    mutating func resolve(_ ask: Ask, yes: Bool, work: Work) -> [Effect] {
        phase = after(ask, yes: yes, work: work)
        return sync() + [.answer(ask, yes: yes)]
    }

    /// A yes: short, exactly "yes" or "yes do it", its speech begun at least `arming` after the question appeared,
    /// with nothing captured before the question in it, before it lapsed. Whether it may have come from the Mac
    /// itself is looked at apart.
    public func approves(_ sentence: Heard, shown: ContinuousClock.Instant, until: ContinuousClock.Instant) -> Bool {
        Session.yeses.contains(sentence.words) && sentence.started >= shown
            && sentence.speech - shown >= Session.arming && sentence.speech < until
            && sentence.ended - sentence.started <= Session.longestYes
    }

    private func after(_ ask: Ask, yes: Bool, work: Work) -> Phase {
        switch ask {
        case .agent: .working(.agent)
        case .plan, .waive, .save, .forgetEverything: yes ? .working(.local) : .listening
        case .offer: yes ? .working(.agent) : .listening
        case .desk: work == .agent ? .working(.agent) : .listening
        }
    }

    private mutating func stop(_ work: Work) -> [Effect] {
        queued = nil
        phase = .stopping(work)
        return [.stopAction]
    }

    private mutating func act(_ text: String, answering: Bool) -> Effect {
        asked = false
        userPaused = false
        phase = .working(.local)
        return .act(text, answering: answering)
    }

    /// One sentence waits for the local command to end; a later one takes its place.
    private mutating func queue(_ text: String, _ words: String, _ route: AgentRoute) -> [Effect] {
        guard Session.request(words), !Session.filler(words) else { return [] }
        queuedRoute = route
        defer { queued = text }
        return queued.map { [.skipped($0)] } ?? []
    }

    /// After something ended: the sentence that waited, if any.
    public mutating func next() -> Effect? {
        guard phase == .listening, !micBusy, let text = queued else { return nil }
        queued = nil
        return act(text, answering: false)
    }

    /// The local command did not understand: the agent takes the sentence.
    public mutating func delegate() -> Bool {
        guard phase == .working(.local) else { return false }
        phase = .working(.agent)
        return true
    }

    /// The agent has been sent the request: it is held at once if there is a reason to (a call began meanwhile),
    /// and what was said since is a correction, as anything said while it works.
    public mutating func agentStarted() -> [Effect] {
        guard phase == .working(.agent) else { return [] }
        agentReady = true
        agentHeld = false
        let held = sync()
        guard let text = queued else { return held }
        queued = nil
        // "Pause" was a request until the agent took over; now it holds it, as anywhere while it works.
        if Session.holdsAgent(Heard.words(text)) {
            userPaused = true
            return held + sync()
        }
        agentHeld = false
        return [.say(text)] + sync()
    }

    /// A question goes up. Only while something runs, and never over another one or while the agent is held;
    /// otherwise it is a no at once.
    public mutating func ask(_ ask: Ask, now: ContinuousClock.Instant = .now) -> Bool {
        guard case let .working(work) = phase else { return false }
        if case .agent = ask, work != .agent || reason != nil { return false }
        reminded = nil
        phase = .question(ask, shown: now, until: now + Session.answerWait, work: work)
        return true
    }

    /// The key for yes, held only while a question is up. As for a spoken one, a press too soon after the question
    /// appeared was meant for something else. An explicit answer doesn't discard words still being heard.
    public mutating func confirm(now: ContinuousClock.Instant = .now) -> [Effect] {
        guard case let .question(ask, shown, until, work) = phase else { return [] }
        guard now - shown >= Session.arming, now < until else { return remind(at: now) }
        userPaused = false
        if case let .agent(id) = ask, reason != nil {
            phase = .working(.agent)
            agentHeld = true
            return [.allowThenHold(id)]
        }
        return resolve(ask, yes: true, work: work)
    }

    /// Esc: no to a question, otherwise it stops what runs. Empty when Esc is not the session's.
    public mutating func escape() -> [Effect] {
        switch phase {
        case let .question(ask, _, _, work):
            // A hold retires a prepared question. Deliver the explicit no while its id is still live.
            phase = after(ask, yes: false, work: work)
            return [.answer(ask, yes: false)] + sync()
        case let .working(work): return stop(work)
        case .stopping, .idle, .listening: return []
        }
    }

    /// The time checks: a lapsed question is a no; two quiet minutes with nothing running end the session.
    public mutating func tick(now: ContinuousClock.Instant = .now) -> [Effect] {
        if speaking.isEmpty { device.expire(at: now) }
        switch phase {
        case let .question(ask, _, until, work) where now >= until:
            // Half a minute old by now: what waited is not run out of the blue.
            return dropQueue() + resolve(ask, yes: false, work: work)
        case .listening where now - lastHeard >= Session.idleEnd:
            // Wait for words begun by the deadline or just after it, not for more noise later. Even a lost result
            // times out.
            if let first = speaking.first, first - lastHeard < Session.idleEnd + Session.lateStart,
               now - first < Session.idleEnd { return [] }
            end()
            return [.end]
        default: return []
        }
    }

    private mutating func dropQueue() -> [Effect] {
        defer { queued = nil }
        return queued.map { [.skipped($0)] } ?? []
    }

    /// What ran has ended. `reply`: the agent's answer, if it was the agent.
    public mutating func finished(reply: String? = nil, now: ContinuousClock.Instant = .now) {
        guard active else { return }
        if let reply { asked = reply.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") }
        if reply != nil { askedAt = now }
        if case .question(.desk, _, _, _) = phase { return }
        phase = .listening
        userPaused = false
        agentReady = false
        agentHeld = false
        following = 0
        switched = false
        lastHeard = now
    }

    /// Another process took the microphone, or let it go. Nothing is heard meanwhile, and the agent holds.
    public mutating func microphone(busy: Bool, now: ContinuousClock.Instant = .now) -> [Effect] {
        guard active, busy != micBusy else { return [] }
        micBusy = busy
        lastHeard = now
        guard busy else { return sync() }
        // What was being said is dropped with the sound.
        dropSpeech()
        return sync() + dropQueue()
    }

    /// The microphone changed or went silent: what was being said is lost, and a question that was up is a no,
    /// since nobody knows what its answer would have come through.
    public mutating func soundLost() -> [Effect] {
        guard active else { return [] }
        dropSpeech()
        if case let .question(ask, _, _, work) = phase { return resolve(ask, yes: false, work: work) }
        return sync()
    }

    /// Words nobody heard may have been "stop" or a correction: the agent waits until the user says something.
    private mutating func dropSpeech() {
        if !speaking.isEmpty { userPaused = true }
        speaking.removeAll()
    }

    /// Only whole phrases, in any combination. Input is Heard.words, so “you're” is “you re”. See Spoken in Ruby.
    static let fillers = ["hm+", "mh+m+", "mm+", "u+h+", "u+m+", "e+r+", "a+h+", "o+h+", "hu+h+",
                          "okay", "ok", "alright", "all right", "yeah",
                          "thank you very much", "thank you", "thanks", "you re welcome", "youre welcome", "you are welcome",
                          "bye", "goodbye", "good bye", "cool", "nice", "great", "wow"]
    static let leadingFillers = "^(?:(?:" + fillers.joined(separator: "|") + ")(?: |$))+"
    private static let onlyFiller = leadingFillers + "$"

    static func filler(_ words: String) -> Bool {
        words.isEmpty || words.range(of: onlyFiller, options: .regularExpression) != nil
    }

    /// Whole requests of one word; any other single word is more likely noise.
    static let single: Set<String> = ["refresh", "reload", "copy", "cut", "paste", "maximize", "minimize", "play", "pause", "rewind", "mute", "unmute"]

    /// Two words or more, or one of `single`, and not a leftover yes or a "hold on".
    private static func request(_ words: String) -> Bool {
        single.contains(words) || (words.contains(" ") && !isYes(words) && !isWait(words))
    }

    /// "Stop" (or "cancel"), alone or with the small words people put around it, never "stop the music".
    public static func isStop(_ words: String) -> Bool {
        ["enough", "halt", "hold up", "scratch that", "ignore that"].contains(words) ||
            words.wholeMatch(of: /(?:(?:no|wait|please|ok|okay|oh|hey|now|just|alright|all right|so|yeah|um|uh) )*(?:stop|cancel)(?: (?:stop|cancel|now|it|that|this|please|right now))*/) != nil
    }

    /// While something runs, a short sentence with "stop" in it is a stop ("stop typing", "I said stop"): stopping
    /// too much is safer than going on. Only stopping some media ("stop the music") is a request of its own.
    public static func stops(_ words: String) -> Bool {
        isStop(words) || words.split(separator: " ").count <= 10 && saysStop(words)
    }

    /// "Stop" in a sentence of any length, unless it is only about some media.
    static func saysStop(_ words: String) -> Bool {
        let media = /\bstop (?:(?:the|my|this|that|all|current|screen|voice|video|audio|playing|recording|listening to) )*(?:music|songs?|tracks?|playlist|album|podcast|radio|audio|sound|videos?|movie|film|episode|playback|playing|recording|stream|streaming|timers?|alarms?|stopwatch|countdown|spotify|youtube)\b/
        return words.replacing(media, with: " ").split(separator: " ").contains("stop")
    }

    /// Bare “pause” is a playback request only when the agent isn't working.
    static func holdsAgent(_ words: String) -> Bool {
        isWait(words) || words.wholeMatch(of: /(?:(?:and|then|no|oh|please|hey|ok|okay|now|just|um|uh|wait|hold on|hang on) )*pause(?: (?:pause|please|now|there|here|for|a|one|moment|second|sec|minute))*/) != nil
    }

    /// Nothing but "wait" or "hold on": neither a stop nor a correction.
    static func isWait(_ words: String) -> Bool {
        words.wholeMatch(of: /(?:(?:and|then|no|oh|ok|okay|hey|please|just|now) )*(?:wait|hold on|hold it|hang on|(?:a|one) (?:moment|second|sec|minute))(?: (?:wait|hold on|hang on|no|please|now|just|a|one|moment|second|sec|minute))*/) != nil
    }

    public static func isStopListening(_ words: String) -> Bool {
        words.wholeMatch(of: /(?:(?:no|please|ok|okay|alright|all right|so|yeah|um|uh|oh|hey|now) )*stop listening(?: (?:please|now))*/) != nil
    }

    static func isNo(_ words: String) -> Bool { ["no", "nope", "no thanks"].contains(words) }

    /// Nothing but a yes, in any wording.
    static func isYes(_ words: String) -> Bool {
        words.wholeMatch(of: /(?:yes|yeah|yep|yup|sure|ok|okay|do it|go ahead)(?: (?:yes|yeah|please|sure|do|it|that|go|ahead|send))*/) != nil
    }

    /// Begins like a yes: asked to say it plainly instead of being taken for a no.
    static func leansYes(_ words: String) -> Bool {
        let list = words.split(separator: " ")
        if isYes(words) { return true }
        guard let first = list.first, list.count <= 6 else { return false }
        return ["yes", "yeah", "yep", "yup", "sure", "ok", "okay"].contains(first)
            && !list.contains { ["no", "not", "don", "dont", "stop", "cancel", "but"].contains($0) }
    }
}
