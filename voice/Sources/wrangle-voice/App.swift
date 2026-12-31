import AppKit
import ApplicationServices
import FluidAudio
import VoiceCore

extension AgentMessage {
    var forTrace: String {
        guard case let .done(text, ran, end, replayed, repaired) = self else { return String(describing: self) }
        let plain = Markdown(String(text.prefix(20_000))).text
        return String(describing: AgentMessage.done(plain, ran: ran, end: end, replayed: replayed, repaired: repaired))
    }
}

@MainActor
final class App: NSObject {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let panel = Panel()
    private var answerTimer: Task<Void, Never>?
    /// Until then Esc puts the answer away.
    private var answerEscape = ContinuousClock.now
    /// The agent's drawing, gone on the next request, when the agent acts and whenever a question is up.
    private let overlay = Overlay()
    private let hotKeys = HotKeys()
    private let ear = Ear()
    private let earlyOpen: Bool
    private var utterances = [(early: EarlyOpen?, origin: Task<ReplayEnd, Never>)]()
    private weak var actingOpening: EarlyOpen?
    private var continuation: (words: String, previous: String)?
    private var completedOpening: (number: Int, words: String, app: NSRunningApplication)?
    private var previousOrigin: ReplayEnd?
    private var opening: EarlyOpen? { utterances.last?.early }
    private var earlyDecline: String? {
        if !earlyOpen { return "disabled" }
        return session.earlyDecline(request: agentRequest != nil, thinking: thinking != nil,
                                    muted: ear.muted, checked: ear.checkedForCall, dry: dry)
    }
    private let textWarmup = TextWarmup()
    private let micWatch = MicWatch()
    private let inputWatch = InputWatch()
    private var lastInput = Date.distantPast
    private var warnedAboutLinks = false
    private let nameWatch = NameWatch()
    /// What the Mac plays while a question is up: a spoken yes counts only in the quiet.
    private let soundWatch = SoundWatch()
    /// Which other process has the microphone.
    private var otherMic: String?
    /// A plain request pasted, and nothing has moved on since: Return would send it.
    private var pasted = false
    var session = Session()
    private var ticker, timer: Task<Void, Never>?
    /// The agent's run and any other job, apart, so a stop reaches both.
    let jobs = Jobs()
    /// The steps for what was said before a pause, in case it was the end. Nothing is sent for them.
    let planned = Ahead<PlanKey, Previewed>()
    private let hinted = Ahead<PlanKey, Previewed>()
    private let thinkAhead: Bool
    private var thinking: PlanKey?
    private var attempts = 0
    /// A running `wrangle do`, and the agent.
    private var local: Process?
    private var preparedPlan: PreparedPlan?
    var agentProcess: Process?
    /// What the app tells the agent: `wrangle agent --session`, one for the whole session.
    var agentInput: FileHandle?
    /// The request the agent works on, until it says that one is over.
    var agentRequest: Request?
    /// Why the agent itself could not run (pi is missing), told about no request.
    private var agentProblem: String?
    private var followUps = [(String, FollowUp, AgentRoute)]()
    private var awaitingReceipt = [String]()
    private var runningAside = false
    private var asideID = 0
    private var granted: Int?
    private enum SwitchPolicy { case pause, returnAndResume, end }
    private static let afterSwitch = SwitchPolicy.pause
    /// What a stopped agent had said by then, if it had already finished.
    private var finishedAnyway: String?
    /// What ran when the last session ended: nothing new starts before it has exited.
    private var leaving: Task<Void, Never>?
    /// The request now being worked on. Whatever reports for an older one is ignored.
    var current = 0
    var steps = [String]()
    /// The microphone is not heard yet: just started, or being opened again.
    private var micOpening = false {
        didSet { if micOpening, !oldValue { openingSince = .now } }
    }
    private var openingSince = ContinuousClock.now
    /// The question on the panel, to show it again.
    private var questionShown = (words: "", more: "")
    /// Until then a moving pointer is only leaving the button.
    private var clickedUntil = ContinuousClock.now
    /// Why the last yes did not count.
    private var questionNote: String?
    /// The shortcut for yes, while this app has it.
    private var yesKey: String?
    /// The app's own note ("Skipped: …"), shown small while it listens.
    var appNote = ""
    private var playbackNotice = false
    /// Fed words end their session by themselves: what came of them stays in view.
    private var lastSaid: Said?
    private var deskQuestions = [Int: Agents.Question]()
    private var deskAsked = 0
    /// The only way anything is started.
    let runner: Runner
    private let chord: String
    private let heard: String?
    #if WRANGLE_VOICE_TEST
    private let feed: [Feed]?
    private var audio = [String: [Float]]()
    #endif
    let dry: Bool
    private let direct: Bool
    /// --mouse: no click is a press by accessibility.
    private let mouse: Bool
    private let carefulClicks: Bool
    /// The last request, when nothing showed that its click worked.
    private var unproven: Plan?
    /// The agent's model, empty for pi's own choice; nil without --agent.
    let agent: String?
    /// Every question is answered yes, without asking.
    private var fullAuto = FullAuto()
    private var autoAnswer: Task<Void, Never>?
    private let autoItem = NSMenuItem(title: "Full auto: never ask me", action: #selector(switchFullAuto), keyEquivalent: "")
    private let picker = ModelPicker()
    private var modelStore: ModelStore { ModelStore(home: runner.seal.home) }
    private var launchedChoice = ModelChoice.automatic
    private var retireAgent = false
    private var modelLabel = ""
    /// Questions to the user's named agent sessions (AgentDesk.swift).
    private let desk: AgentDesk
    /// Saved routines and button names, signed and kept in ~/.wrangle.
    let keptStore: KeptStore
    /// What the last good request was, and whether a card may save it.
    var replayState = ReplayMemory()
    var nextCard = 0
    /// Saved steps loaded once when a session starts, off the main thread.
    var kept: Result<Kept, KeptError>?
    var keptTask: Task<Result<Kept, KeptError>, Never>?
    var keptGeneration = 0
    var keptNoted = false

    struct Request {
        let number: Int
        let text, app: String
        var sounds = [String]()
        var route = AgentRoute()
        var replayName: String? = nil
        /// What he asked to click, kept with this request alone.
        var click: String?
        /// The agent has said something about it, so it was read.
        var known = false
        var again = false
        /// A saved routine never turns into an ordinary spoken request.
        var mayStartAgain: Bool { replayName == nil }

        init(number: Int, text: String, app: String, sounds: [String] = [], route: AgentRoute = AgentRoute(), replayName: String? = nil) {
            self.number = number
            self.text = text
            self.app = app
            self.sounds = sounds
            self.route = route
            self.replayName = replayName
            click = Replay.askedClick(text)
        }
    }

    init(_ launch: Launch, _ runner: Runner) throws {
        self.runner = runner
        chord = launch.chord; dry = launch.dry; heard = launch.heard; agent = launch.agent; direct = launch.direct
        mouse = launch.mouse
        carefulClicks = launch.carefulClicks
        #if WRANGLE_VOICE_TEST
        let feed = try launch.audio.map(Feed.parse)
        self.feed = feed
        #endif
        desk = AgentDesk(runner, chord: chord, dry: dry, speak: launch.speak)
        thinkAhead = launch.thinkAhead
        earlyOpen = launch.earlyOpen
        keptStore = KeptStore(file: KeptStore.defaultFile(), key: KeychainKeptKey())
        super.init()
        ear.playback.enabled = launch.echoFilter
        #if WRANGLE_VOICE_TEST
        // Read once, now: a file changed or swapped later is never heard.
        for case let .file(path) in feed ?? [] where audio[path] == nil {
            guard Feed.trusted(path) else { throw Problem("--audio \(path): only your own files, that no one else can change") }
            audio[path] = try AudioConverter().resampleAudioFile(path: path)
        }
        #endif
    }

    func run() {
        // A reply to an agent that has just ended must not end this app.
        signal(SIGPIPE, SIG_IGN)
        status.button?.image = menuBarIcon()
        let menu = NSMenu()
        menu.addItem(withTitle: "\(keys(chord)) starts or ends a session" + (dry ? " (dry run)" : ""), action: nil,
                     keyEquivalent: "")
        #if WRANGLE_VOICE_TEST
        // `wrangle voice` looks for these words in what it built: never in the app people use.
        menu.addItem(withTitle: "WRANGLE VOICE TEST BUILD: audio files can say yes", action: nil, keyEquivalent: "")
        #endif
        menu.addItem(withTitle: "Say “stop” to stop an action, “stop listening” to end", action: nil, keyEquivalent: "")
        autoItem.target = self
        menu.addItem(autoItem)
        if agent != nil {
            menu.addItem(withTitle: "AI", action: nil, keyEquivalent: "").submenu = picker.menu
            picker.picked = { [weak self] choice in self?.chooseModel(choice) }
            if let warning = loadModels() { note(warning, as: .failure) }
        }
        menu.addItem(withTitle: "End session", action: #selector(endSession), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q").target = self
        status.menu = menu
        hotKeys.change = { [weak self] down in if down { self?.toggle() } }
        hotKeys.cancel = { [weak self] in self?.escape() }
        hotKeys.confirm = { [weak self] in
            guard let self else { return }
            trace("the key for yes")
            apply(session.confirm())
        }
        panel.placed = { [weak self] frame in self?.overlay.avoid(panel: frame) }
        panel.answered = { [weak self] yes in self?.clicked(yes) }
        do { try hotKeys.install(chord) } catch { panel.show(.failure, error.localizedDescription) }
        Hearing.shared.announce = { [weak self] message, style in
            guard let self, Agents.mayAnnounce(session, asking: !deskQuestions.isEmpty) else { return }
            note(message, as: style)
        }
        connectEar()
        connectWatchers()
        if heard == nil {
            Hearing.shared.warm()
            Ear.warm()
            #if WRANGLE_VOICE_TEST
            if feed == nil { Ear.prepare() }
            #else
            Ear.prepare()
            #endif
        }
        connectDesk()
        if !dry { askToControl() }
        #if WRANGLE_VOICE_TEST
        // Fed words or audio: the session starts by itself, in a test build only. Otherwise it takes the shortcut.
        if heard != nil || feed != nil {
            Task {
                try? await Task.sleep(for: .seconds(1))
                if !session.active { toggle() }
            }
        }
        #endif
        NSApp.run()
    }

    // The wrangle mark as a template, so the menu bar colours it; a microphone if the app has lost its picture.
    private func menuBarIcon() -> NSImage? {
        guard let url = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "png"),
              let image = NSImage(contentsOf: url)
        else { return NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Wrangle Voice") }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        image.accessibilityDescription = "Wrangle Voice"
        return image
    }

    // Asked at launch, so macOS lists the app in System Settings before the first request needs it.
    private func askToControl() {
        let prompt = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(prompt)
        let sees = CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
        let missing = Permission.missing(control: trusted, screen: sees)
        guard !missing.isEmpty else { return }
        note("Allow Wrangle Voice\nSystem Settings > Privacy & Security: \(missing.joined(separator: ", "))", as: .failure)
    }

    @objc private func quit() { desk.stop(); endSession(); NSApp.terminate(nil) }

    private func connectDesk() {
        desk.present = { [weak self] style, heading, detail, hint, seconds in
            guard let self else { return }
            timer?.cancel()
            // An agent's words, and in a session they stay while it listens on.
            let said = Said(agent: detail, heading: heading, failed: style == .failure, quoted: style == .agent)
            panel.unsay()
            say(said, for: seconds)
            if said == nil || style == .ask { panel.show(style, heading, more: hint) } else {
                // Red only while it does listen.
                panel.show(!session.active ? .done : session.micBusy || micOpening ? .paused : .listening, more: hint)
            }
            guard let seconds else { return }
            timer = Task { [weak self] in
                try? await Task.sleep(for: seconds)
                guard let self, !Task.isCancelled else { return }
                // What goes on by now, which may be a question.
                if session.active { refreshPanel() } else { panel.hide() }
            }
        }
        desk.dismiss = { [weak self] in
            guard let self else { return }
            panel.unsay()
            if session.active { refreshPanel() } else { panel.hide() }
        }
        desk.state = { [weak self] in (self?.session ?? Session(), self?.local != nil || self?.agentProcess != nil) }
        desk.escapeKey = { [weak self] _ in self?.refreshEscape() }
        desk.warm()
    }

    private func connectWatchers() {
        nameWatch.changed = { Hearing.shared.expect($0) }
        micWatch.changed = { [weak self] recording in
            guard let self, session.active else { return }
            let other = recording.other
            trace("other microphone user: \(other ?? (recording == .unknown ? "unknown" : "none"))\(micWatch.source.map { " (\($0))" } ?? "")")
            otherMic = other
            ear.checkedForCall = recording == .idle
            ear.muted = other != nil
            apply(session.microphone(busy: other != nil))
            refreshPanel()
        }
        soundWatch.changed = { [weak self] in
            guard let self, session.question != nil else { return }
            showQuestion()
        }
        inputWatch.used = { [weak self] moved in
            // The pointer on its way from Yes takes nothing over.
            guard let self, !moved || .now >= clickedUntil else { return }
            if !moved { lastInput = Date() }
            for item in utterances { item.early?.userInput(moved: moved) }
            actingOpening?.userInput(moved: moved)
            let effects = session.userInput()
            guard !effects.isEmpty else { return }
            trace("the user used the mouse or keyboard")
            apply(effects)
        }
    }

    private func connectEar() {
        ear.playback.unavailable = { [weak self] in
            guard let self, session.active else { return }
            playbackNotice = true
            if session.phase == .listening { showListening() }
        }
        ear.wantsGuesses = { [weak self] in self?.opening?.fast == true }
        ear.dropped = { [weak self] in
            guard let self else { return }
            for case let item? in utterances.map(\.early) where item.opened { Task { await item.restore() } }
            utterances.removeAll()
            previousOrigin = nil
            continuation = nil
            completedOpening = nil
        }
        ear.started = { [weak self] in
            guard let self else { return }
            nameWatch.refresh()
            trace("speech starts")
            let front = NSWorkspace.shared.frontmostApplication
            let app = front?.localizedName ?? "", bundle = front?.bundleIdentifier ?? ""
            let pid = front?.processIdentifier ?? 0
            let origin = Task { ReplayEnd(app: app, bundle: bundle, site: await FrontSiteRead.read(bundle: bundle, pid: pid)) }
            var early: EarlyOpen?
            if let reason = earlyDecline { trace("early declined: \(reason)") }
            else if let front, let rules = runner.seal.destinations {
                early = EarlyOpen(front, rules: rules) { [weak self] line in self?.trace(line) }
            } else { trace("early declined: missing front or rules") }
            utterances.append((early, origin))
            desk.hush()
            apply(session.speechStarted())
        }
        ear.partial = { [weak self] text in
            guard let self, session.phase == .listening, !session.micBusy else { return }
            if !text.isEmpty { panel.show(.listening, text) }
            guard let opening, opening.fast, !possiblePick(text) else { return }
            let request = session.request(in: text)
            let decline = earlyDecline
            guard decline == nil, case let .success(saved)? = kept,
                  Replay.command(request ?? text, kept: saved) == nil, saved.routine(named: request ?? text) == nil
            else {
                trace("early declined: \(decline ?? "unavailable or saved command")")
                opening.userInput(); return
            }
            // A fragment like “okay, go” isn't a request yet. It can't authorize
            // a prefix, but it isn't user input that vetoes later confirmed words.
            if request == nil, Heard.words(text).contains(" ") { opening.declinePrefix(); return }
            opening.observe(text)
        }
        ear.level = { [weak self] value in
            guard let self, session.active, session.phase == .listening, !micOpening else { return }
            panel.level(value)
        }
        ear.sentence = { [weak self] heard in await self?.hear(heard) }
        ear.pauseTrace = { [weak self] stage in self?.trace("pause \(stage)") }
        ear.hint = { [weak self] text in
            guard let self, let text else { self?.hinted.drop(); return }
            plan(ahead: text, hint: true)
        }
        ear.paused = { [weak self] text in self?.plan(ahead: text) }
        ear.resumed = { [weak self] in
            self?.planned.drop()
            self?.discardThought()
        }
        ear.lost = { [weak self] in
            guard let self, session.active else { return }
            trace("the microphone changed")
            micOpening = true
            apply(session.soundLost())
            refreshPanel()
        }
        ear.opened = { [weak self] in
            guard let self, session.active else { return }
            trace("microphone open, \(ContinuousClock.now - openingSince) after it was asked for")
            micOpening = false
            refreshPanel()
        }
        ear.failed = { [weak self] message in
            guard let self, session.active else { return }
            endSession()
            note(message, as: .failure)
        }
    }

    // MARK: The session

    private func toggle() {
        switch session.toggle() {
        case .start: startSession()
        default: endSession()
        }
    }

    private func startSession() {
        trace("session starts")
        if !dry {
            textWarmup.start { [weak self] in
                let start = ContinuousClock.now
                TextWarmup.readWords()
                Task { @MainActor in self?.trace("reader warm-up in \(start.duration(to: .now))") }
            }
        }
        // Input between sessions is unobserved. Never carry the undo shortcut across that gap.
        lastInput = Date()
        attempts = 0
        // Whatever still reports for the last session is about none of this one's requests.
        current += 1
        overlay.clear()
        desk.hush()
        timer?.cancel()
        panel.unsay()
        appNote = ""
        refreshModels()
        lastSaid = nil
        replayState.ended()
        keptSessionStarted()
        pasted = false
        otherMic = nil
        ear.checkedForCall = false
        ear.muted = false
        // Fed words and files need no microphone.
        #if WRANGLE_VOICE_TEST
        micOpening = heard == nil && feed == nil
        #else
        micOpening = heard == nil
        #endif
        showListening()
        micWatch.start()
        inputWatch.start()
        Hearing.shared.listening = true
        if Hearing.shared.vocabulary { nameWatch.start() }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                apply(session.tick())
            }
        }
        if let heard {
            Task { await hear(Heard(heard, started: .now, ended: .now)) }
            return
        }
        #if WRANGLE_VOICE_TEST
        if let feed {
            // Files have no speaker to echo the Mac.
            session.echoFree = true
            ear.files(feed, audio: audio) { [weak self] in self?.session ?? Session() }
            return
        }
        #endif
        session.echoFree = false
        ear.microphone()
    }

    /// Ends the session and stops everything: actions, the agent, the microphone.
    @objc private func endSession() {
        // The session may already have ended itself ("stop listening", two quiet minutes): the rest still runs.
        let was = ticker != nil
        trace("session ends")
        textWarmup.stop()
        session.end()
        panel.device = nil
        ticker?.cancel(); ticker = nil
        ear.stop()
        ear.muted = false
        micWatch.stop()
        inputWatch.stop()
        nameWatch.stop()
        Hearing.shared.listening = false
        let work = stopWork()
        endAgent()
        leaving = Task { await work?.value }
        deskQuestions = [:]
        replayState.ended()
        keptSessionEnded()
        overlay.clear()
        refreshEscape()
        guard was else { return }
        panel.unsay()
        note("Take care now", as: .done)
        refreshEscape()
        // Fed words: what came of them stays in view.
        if heard != nil { say(lastSaid) }
    }

    /// WRANGLE_VOICE_TRACE=1: what the session heard and did, on stderr, for tests with --audio.
    private let tracing = ProcessInfo.processInfo.environment["WRANGLE_VOICE_TRACE"] == "1"
    private func trace(_ line: @autoclosure () -> String) {
        guard tracing else { return }
        FileHandle.standardError.write(Data("[\(Date().formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))] \(line())\n".utf8))
    }

    private func device(_ heard: Heard) async -> DeviceReply? {
        guard let query = session.device.query(heard, in: session) else { return nil }
        planned.drop()
        switch query {
        case let .refuse(reply): return reply
        case let .check(args, fallback):
            return await DeviceReply.check(expecting: args.count > 1) { [runner] in
                try await runner.ready(["__device"] + args)
            } ?? fallback
        }
    }

    private func hear(_ heard: Heard) async {
        let item = utterances.isEmpty ? nil : utterances.removeFirst()
        let early = item?.early?.opened == true ? item?.early : nil
        let origin = await item?.origin.value ?? ReplayEnd(app: "", bundle: "", site: "")
        var heard = heard
        if heard.following != nil, let previousOrigin { heard.route.origins.append(previousOrigin) }
        heard.route.origins.append(origin)
        previousOrigin = origin
        if let early {
            actingOpening = early
            if session.request(in: heard.text) == nil { await early.restore() }
        }
        let reply = await device(heard)
        guard !Task.isCancelled, session.active else { return }
        if reply == nil, !session.micBusy, let on = FullAuto.command(heard.text) {
            await early?.restore()
            guard !Task.isCancelled, session.active, !session.micBusy else { return }
            apply(session.tookSetting())
            setFullAuto(on)
            return
        }
        if agent != nil, reply == nil, !session.micBusy, let pick = picker.list.command(heard.text) {
            await early?.restore()
            guard !Task.isCancelled, session.active, !session.micBusy else { return }
            apply(session.tookSetting())
            chooseModel(pick)
            return
        }
        let before = session.phase
        var sound = Sound.unknown
        if case let .question(_, shown, _, _) = before {
            sound = desk.spoke(since: shown) ? .playing("Wrangle Voice") : soundWatch.during(shown, heard.ended)
        }
        // Words the speech model could not read may have been a correction: the agent waits for the next ones.
        if heard.words.isEmpty, before == .working(.agent), let note = Hearing.shared.take() {
            appNote = note
            apply(session.userInput())
        }
        if let previous = heard.following, session.question == nil, reply == nil {
            continuation = (heard.words, previous)
        }
        let effects = session.heard(heard, sound: sound, device: reply,
                                    followUps: !dry && agentRequest?.mayStartAgain == true)
        attempts = 0
        if case let .act(text, false)? = effects.first { validateThought(text) } else { discardThought() }
        var timing = ""
        if tracing, case let .question(_, shown, _, _) = before {
            timing = " (begun \(heard.started - shown) after the question, sound: \(sound)\(soundWatch.diagnostics(through: heard.ended)))"
        }
        trace("heard \"\(heard.text)\"\(timing) -> \(effects) now \(session.phase)")
        // Nothing made of it because the speech model is not ready, or failed: said, not swallowed.
        if heard.words.isEmpty, session.phase == .listening, let note = Hearing.shared.take() {
            appNote = note
        }
        apply(effects, early: early, route: heard.route)
        if effects.isEmpty { refreshPanel() }
    }

    func apply(_ effects: [Session.Effect], early: EarlyOpen? = nil, route spoken: AgentRoute? = nil) {
        // A delayed act or correction belongs to the queued sentence, not today's front app.
        let route = spoken ?? session.queuedRoute
        panel.device = session.device.label
        for effect in effects {
            trace("do \(effect)")
            switch effect {
            case .start: startSession()
            case .end: endSession(); return
            case let .act(text, answering):
                discardPreparedPlan()
                current += 1
                let number = current
                jobs.start { [weak self] in await self?.act(text, answering: answering, number: number, early: early, route: route) }
            case .stopAction: stopAction()
            case .hold: discardPreparedPlan(); tell(.hold); showAgent()
            case .resume: tell(.resume); showAgent()
            case let .say(text): tell(.say(text, app: route.origins.last?.bundle ?? "", route: route)); showAgent("Correction: “\(brief(text, lines: 2, characters: 200))”")
            case let .follow(text, kind):
                followUps.append((text, kind, route))
                if followUps.count == 1 {
                    let number = current
                    jobs.start { [weak self] in await self?.follow(number) }
                }
            case let .device(reply):
                if session.question != nil { questionNote = reply.message; showQuestion() }
                else if session.phase == .working(.agent) { showAgent(reply.message) }
                else if session.phase == .listening { done(reply.message, as: reply.mac ? .done : .failure, number: current) }
                else { panel.show(.failure, reply.message) }
            case .sayAgain: questionNote = Hint.again; showQuestion()
            case let .refused(sound): questionNote = Hint.refused(sound); showQuestion()
            case let .skipped(text):
                appNote = "Skipped: “\(brief(text, lines: 2, characters: 200))”"
            case let .answer(ask, yes): resolve(ask, yes: yes)
            case let .allowThenHold(id): tell(.allowThenHold(id)); showAgent()
            }
        }
        refreshEscape()
    }

    /// Esc is taken only while something runs or a question is up, the desk needs it, or a card is being read. The
    /// key for yes, and the watch on the Mac's sound, last only as long as a question.
    private func refreshEscape() {
        let asks = session.question != nil
        let chord = yesChord(besides: self.chord)
        yesKey = hotKeys.enableYes(asks, chord) ? chord : nil
        // Fed words have nobody to say yes, and files cannot hear the Mac.
        if heard == nil, !session.echoFree, case let .question(_, since, _, _) = session.phase {
            soundWatch.start(ear.playback.activity, since: since)
        } else { soundWatch.stop() }
        try? hotKeys.enableEscape(session.holdsEscape || desk.wantsEscape || Drawing.holdsEscape(session)
            || Said.holdsEscape(up: panel.answers, until: answerEscape))
    }

    /// Yes or No on the panel, with the mouse. As with the key, a yes too soon after the question came up was meant for
    /// what was there before.
    private func clicked(_ yes: Bool) {
        guard session.question != nil else { return }
        trace("a click on \(yes ? "yes" : "no")")
        guard yes else { return escape() }
        let effects = session.confirm()
        if effects == [.sayAgain] {
            questionNote = Hint.clickAgain
            return showQuestion()
        }
        clickedUntil = .now + .seconds(1.5)
        apply(effects)
    }

    private func escape() {
        planned.drop()
        let effects = session.escape()
        guard effects.isEmpty else { apply(effects); return }
        _ = desk.escape()
        panel.unsay()
        refreshEscape()
    }

    /// Tells the local command and the agent to stop, whatever the app believes is running. Returns the local job,
    /// which ends once its tools have exited.
    private func stopWork() -> Task<Void, Never>? {
        discardPreparedPlan()
        overlay.clear()
        followUps.removeAll()
        awaitingReceipt.removeAll()
        runningAside = false
        let work = jobs.work
        planned.drop()
        jobs.cancel()
        tell(.stop)
        if let local { Self.end(local) }
        return work
    }

    /// Stops only what runs now, and says so once it has really exited: until then keys may still go out.
    private func stopAction() {
        let work = stopWork()
        guard case .stopping = session.phase else {
            // Nothing ran: "stop" puts the answer away.
            panel.unsay()
            refreshEscape()
            return refreshPanel()
        }
        panel.show(.working, "Stopping…")
        let number = current
        finishedAnyway = nil
        Task {
            await work?.value
            // The agent answers for its own tools: "Stopped" comes after they have exited.
            let until = ContinuousClock.now + .seconds(10)
            while agentRequest?.number == number, .now < until { try? await Task.sleep(for: .milliseconds(30)) }
            guard number == current else { return }
            if agentRequest?.number == number { endAgent() }
            guard let text = finishedAnyway else { done("Stopped", as: .done, number: number); return }
            done(Said(agent: text), number: number)
            appNote = "Already finished"
            refreshPanel()
        }
    }

    /// TERM to the tool, and to its process group when it leads one, so the Mac tool lets go of any key or button
    /// it holds; KILL if it is still there after two seconds.
    static func end(_ child: Process) {
        let pid = child.processIdentifier
        guard child.isRunning, pid > 0 else { return }
        let target = getpgid(pid) == pid ? -pid : pid
        kill(target, SIGTERM)
        Task {
            try? await Task.sleep(for: .seconds(2))
            if child.isRunning { kill(target, SIGKILL) }
        }
    }

    /// The agent goes with the session: told to stop, its input closed, ended if it lingers.
    private func endAgent() {
        thinking = nil
        retireAgent = false
        modelLabel = ""
        tell(.stop)
        try? agentInput?.close()
        agentInput = nil
        agentRequest = nil
        guard let child = agentProcess else { return }
        agentProcess = nil
        Task {
            try? await Task.sleep(for: .seconds(3))
            if child.isRunning { child.terminate() }
            try? await Task.sleep(for: .seconds(2))
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }
    }

    // MARK: The panel

    /// The panel for what is going on now.
    private func refreshPanel() {
        switch session.phase {
        case .listening: showListening()
        case .question: showQuestion()
        case .working(.agent): showAgent()
        case .idle, .working, .stopping: break
        }
    }

    private var callHeading: String { "Paused: \(otherMic ?? "another app") is using the microphone" }

    private func showListening() {
        guard session.active else { return }
        if micOpening, !session.micBusy {
            panel.show(.working, "Opening the microphone…", more: appNote)
            return
        }
        if playbackNotice, !session.micBusy {
            playbackNotice = false
            appNote = "Can’t filter Mac audio. Listening with the microphone alone."
        }
        guard session.micBusy else { return panel.show(.listening, more: appNote) }
        panel.show(.paused, callHeading, more: [appNote, Hint.paused(chord, esc: false)].filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    /// Something to say outside a session.
    func note(_ message: String, as style: Panel.Style) {
        timer?.cancel()
        let parts = message.split(separator: "\n", maxSplits: 1).map(String.init)
        var heading = parts.first ?? message
        if style == .done, heading.hasPrefix("✓ ") { heading.removeFirst(2) }
        if session.active {
            appNote = message
            showListening()
            return
        }
        panel.unsay()
        panel.show(style, heading, more: parts.count > 1 ? parts[1] : "")
        timer = Task { [panel] in
            try? await Task.sleep(for: .seconds(style == .done ? 4 : 7))
            if !Task.isCancelled { panel.hide() }
        }
    }

    /// An answer. In a session it stays until the next one, a question, a click or the end; outside one, long enough
    /// to read.
    private func say(_ said: Said?, for time: Duration? = nil) {
        guard let said else { return }
        answerTimer?.cancel()
        panel.say(said)
        let time = time ?? .seconds(said.seconds)
        answerEscape = .now + time
        refreshEscape()
        answerTimer = Task { [weak self] in
            try? await Task.sleep(for: time)
            guard let self, !Task.isCancelled else { return }
            if !session.active, panel.answers { panel.hide() }
            refreshEscape()
        }
    }

    /// A request has ended, in the app's own words.
    func done(_ message: String, as style: Panel.Style, number: Int) {
        done(Said(result: message, failed: style == .failure), number: number)
    }

    /// A request has ended: what came of it is shown, nothing when there is nothing to say.
    func done(_ said: Said?, number: Int, reply: String? = nil) {
        guard number == current, session.active else { return }
        trace("done \(said.map { "\($0.title): \(Plan.withoutNames($0.text))" } ?? "")")
        session.finished(reply: reply)
        appNote = Hearing.shared.take() ?? ""
        lastSaid = said
        if session.question == nil { say(said); showListening() }
        refreshEscape()
        if let next = session.next() { apply([next]); return }
        // Fed words: one request, then the session ends.
        if heard != nil {
            Task {
                try? await Task.sleep(for: .seconds(4))
                if session.phase == .listening { endSession() }
            }
        }
    }

    private func discardPreparedPlan() {
        preparedPlan?.cancel()
        preparedPlan = nil
    }

    func putQuestion(_ question: String, detail: String) {
        discardPreparedPlan()
        trace("ask \(question) / \(detail)")
        overlay.clear()
        // No words of an agent beside a question.
        panel.unsay()
        questionShown = Talk.question(question, detail: detail)
        questionNote = nil
        refreshEscape()
        showQuestion()
        answerAutomatically()
    }

    // MARK: Full auto

    @objc private func switchFullAuto() { setFullAuto(!fullAuto.isOn()) }

    private func setFullAuto(_ on: Bool) {
        fullAuto.set(on)
        trace("full auto \(on ? "on" : "off")")
        showFullAuto()
        let message = on ? "Full auto is on: I won’t ask before a step. Say “full auto off” to end it." : "Full auto is off: I ask before risky steps."
        switch session.phase {
        case .question:
            questionNote = message
            showQuestion()
            answerAutomatically()
        case .working(.agent): showAgent(message)
        case .working, .stopping: panel.show(.working, message)
        case .idle, .listening: note(message, as: .done)
        }
    }

    /// Beside the icon in the menu bar for as long as it is on.
    private func showFullAuto() {
        let on = fullAuto.isOn()
        autoItem.state = on ? .on : .off
        status.length = on ? NSStatusItem.variableLength : NSStatusItem.squareLength
        status.button?.title = on ? " Auto" : ""
        status.button?.imagePosition = on ? .imageLeading : .imageOnly
    }

    /// The question stands a moment, and longer while the user speaks: that may be "stop", which ends it.
    private func answerAutomatically() {
        autoAnswer?.cancel()
        showFullAuto()
        guard fullAuto.isOn(), let asked = session.question else { return }
        autoAnswer = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .milliseconds(150))
                guard let self, !Task.isCancelled, session.question == asked, fullAuto.isOn() else { return }
                let effects = session.approveAutomatically()
                guard !effects.isEmpty else { continue }
                trace("full auto: yes to \(questionShown.words)")
                apply(effects)
                return
            }
        }
    }

    private func showQuestion() {
        let sound = soundWatch.now
        let permission = sound == .unknown && heard == nil && !session.echoFree
            ? "Allow Screen & System Audio Recording to check for silence." : ""
        let current = Hint.question(spoken: heard == nil, sound: sound)
        let usual = session.micBusy ? Hint.pausedQuestion
            : [questionNote ?? "", current, permission].filter { !$0.isEmpty }.joined(separator: "\n")
        panel.show(.ask, questionShown.words, more: [questionShown.more, usual].filter { !$0.isEmpty }.joined(separator: "\n"),
                   yes: yesKey.map(keys))
    }

    /// The agent at work, or why it waits.
    private func showAgent(_ heading: String? = nil, notice: String = "") {
        guard session.phase == .working(.agent) else { return }
        let why: String? = switch session.holding {
        case .call: callHeading
        case .user: "Paused. Say continue."
        case .speech: "Holding while you speak…"
        case nil: nil
        }
        let detail = [modelLabel, notice, session.micBusy ? Hint.paused(chord, esc: true) : ""].filter { !$0.isEmpty }
        panel.show(why == nil ? .agent : .paused, why ?? heading ?? Talk.step(steps.last ?? ""), more: detail.joined(separator: " · "))
    }

    // MARK: Speech during an agent request

    private func follow(_ number: Int) async {
        while let (text, kind, route) = followUps.first, agentRequest?.number == number, !Task.isCancelled {
            var switched = false, corrected = false, trouble: String?
            switch kind {
            case .control, .correction:
                tell(.say(text, app: route.origins.last?.bundle ?? "", route: route))
                corrected = true
            case .local,
                 .remark where SpecialName.good(text) != nil:
                (switched, trouble) = await aside(text, route: route, number: number)
            case .remark, .agent:
                if kind == .agent { awaitingReceipt.append(text) }
                tell(.remark(request: number, text: text, route: route, directed: kind == .agent))
            case .heard: break
            }
            guard !Task.isCancelled, agentRequest?.number == number, !followUps.isEmpty else { return }
            followUps.removeFirst()
            apply(session.followed(switchedApp: switched, corrected: corrected, directed: kind == .agent))
            showAgent(trouble ?? "Heard: \(brief(text, lines: 2, characters: 160))")
            if kind == .heard {
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1.5))
                    if self?.agentRequest?.number == number { self?.showAgent() }
                }
            }
        }
    }

    private func aside(_ text: String, route: AgentRoute, number: Int) async -> (switched: Bool, trouble: String?) {
        let busy = "Couldn't do that now"
        let good = SpecialName.good(text) != nil
        func passOn() -> (Bool, String?) {
            if !Task.isCancelled, agentRequest?.number == number {
                if !good { awaitingReceipt.append(text) }
                tell(.remark(request: number, text: text, route: route, directed: !good, fallback: !good))
            }
            return (false, nil)
        }
        guard let front = NSWorkspace.shared.frontmostApplication, let app = front.localizedName,
              let bundle = front.bundleIdentifier, route.origins.last?.bundle == bundle else { return passOn() }
        guard let previewed = await FollowUp.limited({ try? await self.invoke(self.preview(text, app)) }) else {
            return (false, busy)
        }
        guard let (batch, status) = previewed, !Task.isCancelled, agentRequest?.number == number else { return passOn() }
        var plan = status == 0 ? try? Plan(request: text, batch: batch, app: app, bundle: bundle) : nil
        let special = status == 2 ? SpecialName.close(text).map { _ in "close" } ?? SpecialName.good(text).map { _ in "open" } : nil
        guard let plannedAction = plan?.asideAction ?? special else { return passOn() }
        if good {
            guard status == 2, await goodTarget(text, front: front) != nil, !Task.isCancelled,
                  agentRequest?.number == number, front.isActive else { return passOn() }
        }
        let spokenClick = plan?.searchesOtherWindows == true
        plan?.spokenClick = spokenClick
        plan?.route = route
        asideID += 1
        let id = asideID
        tell(.aside(request: number, id: id))
        let deadline = ContinuousClock.now + .seconds(10)
        while granted != id {
            guard !Task.isCancelled, agentRequest?.number == number else { return (false, nil) }
            if .now >= deadline {
                tell(.withdraw(request: number, id: id))
                return (false, busy)
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard !Task.isCancelled, agentRequest?.number == number else { return (false, nil) }
        guard front.isActive, !session.micBusy else {
            tell(.changed(request: number, id: id, action: nil))
            return passOn()
        }
        overlay.clear()
        runningAside = true
        let outcome = await FollowUp.limited { [plan] in
            if let plan { return await self.run(plan, number: number, fallbackOnNotFound: true, aside: true) }
            do {
                return try await self.special(text, front: front, number: number, aside: true)
            } catch { return .uncertain }
        } ?? .uncertain
        guard !Task.isCancelled, agentRequest?.number == number else { return (false, nil) }
        runningAside = false
        // The app lookup missed, but its click worked. Report what actually happened and
        // resume as for a click, not as if we had switched the agent to another app.
        let action = outcome == .clickedInstead ? "click" : plannedAction
        let result = outcome == .clickedInstead ? RunResult.finished : outcome
        trace("local during agent: \(action) \(result)")
        let unknown = action == "close" ? "unverified-close" : "unknown"
        tell(.changed(request: number, id: id, action: result == .notFound ? nil : result == .uncertain ? unknown : action))
        if result == .notFound {
            _ = passOn()
            return (!front.isActive, nil)
        }
        let warning = action == "close" ? Self.closeWarning : "That may have worked. Check before repeating it."
        let trouble = result == .uncertain ? warning : nil
        guard !front.isActive || action == "settings" || (action != "click" && plan?.namedDestination != nil) else { return (false, trouble) }
        switch Self.afterSwitch {
        case .pause: return (true, trouble)
        case .returnAndResume: return (!front.activate(), trouble)
        case .end: apply(session.escape()); return (false, trouble)
        }
    }

    // MARK: Requests

    private func act(_ spoken: String, answering: Bool, number: Int, early: EarlyOpen?, route: AgentRoute) async {
        fullAuto.used()
        showFullAuto()
        var route = route
        let follow = continuation
        continuation = nil
        let completed = completedOpening
        completedOpening = nil
        var request = spoken
        var continuedIn: NSRunningApplication?
        if !answering, let follow, follow.words == Heard.words(spoken), let completed, completed.number == number - 1,
           completed.words == Heard.words(follow.previous), let rest = Continuation.remainder(spoken, after: follow.previous) {
            request = rest
            continuedIn = completed.app
        }
        defer { if number == current { discardThought() } }
        overlay.clear()
        panel.show(.working, request)
        // What the last session was doing has to be gone before anything new is sent.
        await leaving?.value
        do {
            try Task.checkCancellation()
            if let continuedIn, !continuedIn.isActive { throw Problem("The opened app is no longer in front.") }
            if let early, case let .success(saved)? = kept,
               Replay.command(request, kept: saved) != nil || saved.routine(named: request) != nil {
                await early.restore()
            }
            if try await replay(request, number: number) { return }
            try Task.checkCancellation()
            switch try await desk.take(request) {
            case .notMine: break
            case let .shown(style, text): done(text, as: style, number: number); return
            case let .ask(question, heading, detail):
                deskAsked += 1
                deskQuestions[deskAsked] = question
                guard session.ask(.desk(deskAsked)) else { return }
                putQuestion(heading, detail: detail)
                return
            }
            try Task.checkCancellation()
            // Settled now, for every sentence, and named in any question: the run happens there, or not at all.
            let front = continuedIn ?? early?.original ?? NSWorkspace.shared.frontmostApplication
            guard let app = front?.localizedName, !app.isEmpty else {
                throw Problem("Cannot tell which app is in front.")
            }
            let replying = answering && agent != nil
            if Heard.words(request).wholeMatch(of: /(?:please )?(?:reload|refresh)(?: (?:the )?(?:page|tab))?/) != nil,
               runner.seal.destinations?.browsers.contains(front?.bundleIdentifier?.lowercased() ?? "") != true {
                throw Problem("Reload needs a browser in front.")
            }
            if !replying, !dry, let front,
               try await openRow(request, front: front, early: early, number: number, route: route) { return }
            let known = await planned.take(PlanKey(request: request, app: app, bundle: front?.bundleIdentifier ?? "",
                                                   process: front?.processIdentifier ?? 0))
            try Task.checkCancellation()
            if known != nil { trace("planned in the pause") }
            let (batch, status) = if let known { (known.output, known.status) } else { try await invoke(preview(request, app)) }
            try Task.checkCancellation()
            let ongoing = status == 2 ? await early?.continuing(request) : nil
            if status != 0, ongoing == nil, let early {
                await early.restore()
                guard early.original.isActive else { throw Problem("The original app is no longer in front.") }
                try Task.checkCancellation()
            }
            if status == 2, ongoing == nil, !replying, !dry, let front,
               try await special(request, front: front, number: number, aside: false) != .notFound { return }
            if status == 2, ongoing == nil, !dry, !mouse, SpecialName.good(request) == nil, let front,
               let click = Misheard(request, app: app, bundle: front.bundleIdentifier ?? ""),
               try await press(click, pid: front.processIdentifier, number: number) { return }
            if replying, status != 0, session.delegate() {
                startAgent(request, app: app, number: number, route: route)
                return
            }
            if status == 2, agent != nil, !dry {
                let destination = ongoing ?? continuedIn
                if let destination, !destination.isActive { throw Problem("The opened app is no longer in front.") }
                let app = destination?.localizedName ?? app
                route.opened = destination != nil
                let request = destination == nil ? request : spoken
                if direct, session.delegate() {
                    startAgent(request, app: app, number: number, route: route)
                    return
                }
                guard request == brief(request, lines: 3, characters: 300) else {
                    throw Problem("Too long to confirm. Try a shorter request.")
                }
                guard session.ask(.offer(request, app: app, route: route)) else { return }
                putQuestion("Ask the agent?", detail: "“\(request)”\nIt looks at \(app) and acts there.")
                return
            }
            guard status == 0 else { throw Problem(batch) }
            var plan = try Plan(request: request, batch: batch, app: app, bundle: front?.bundleIdentifier ?? "", said: continuedIn == nil ? nil : spoken)
            if replying, !plan.interruptsAnswer(sites: runner.seal.destinations?.sites ?? [:]), session.delegate() {
                startAgent(request, app: app, number: number, route: route)
                return
            }
            route.opened = continuedIn != nil
            plan.route = route
            plan.spokenClick = plan.searchesOtherWindows
            if dry { done("Dry run, would:\n\(plan.summary)", as: .done, number: number); return }
            let final = try await early?.reconcile(plan) ?? plan
            try Task.checkCancellation()
            if final.openedPID != nil, final.settingsPage != nil {
                // The pinned settings command already ran, including its full preview check.
                done(final.summary, as: .done, number: number)
                return
            }
            if await runOrAsk(final, number: number, fallbackOnNotFound: replying) == .notFound, session.delegate() {
                startAgent(request, app: app, number: number, route: route)
            }
        } catch {
            if !Task.isCancelled { done(error.localizedDescription, as: .failure, number: number) }
        }
    }

    /// Only a definite miss, never a timed-out or unverified press, can transfer
    /// the unfinished work to the agent. Keep the original model-routing context.
    private func openRow(_ request: String, front: NSRunningApplication, early: EarlyOpen?,
                         number: Int, route: AgentRoute) async throws -> Bool {
        guard let destination = DirectWords.destination(request), let rules = runner.seal.destinations,
              let url = EarlyOpen.installed(destination.app), let id = Bundle(url: url)?.bundleIdentifier,
              ScreenNames.maySearch(destination.app, file: url.deletingPathExtension().lastPathComponent, bundle: id, rules: rules),
              let original = front.localizedName else { return false }
        // "Go to" a site named to a browser is an address, not something on its page.
        if rules.browsers.contains(id.lowercased()), rules.sites[Heard.words(destination.row)] != nil { return false }
        let opening = "open \(destination.app)"
        let (batch, status) = try await invoke(preview(opening, original))
        guard status == 0 else { return false }
        let plan = try Plan(request: opening, batch: batch, app: original, bundle: front.bundleIdentifier ?? "")
        guard !plan.risky, plan.shortPause, plan.firstOpening?.url == nil,
              plan.firstOpening?.app?.caseInsensitiveCompare(destination.app) == .orderedSame else { return false }
        let agreed = try await early?.reconcile(plan) ?? plan
        try Task.checkCancellation()
        if agreed.openedPID == nil {
            guard front.isActive else { throw Problem("The original app is no longer in front.") }
            let (output, code) = try await invoke(plan.arguments, expected: batch, [:])
            guard code == 0 else { throw Problem(Plan.failure(output)) }
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while NSWorkspace.shared.frontmostApplication?.bundleIdentifier != id, .now < deadline {
            try await Task.sleep(for: .milliseconds(40))
        }
        guard let target = NSWorkspace.shared.frontmostApplication, target.bundleIdentifier == id,
              let app = target.localizedName, searchable(target) != nil else { throw Problem("The opened app is not in front.") }
        var route = route
        route.opened = true
        let groups = !ScreenNames.hasMessages(app: app, bundle: id)
        var found = DirectWords.Row.none
        for attempt in 0..<5 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(100)) }
            try Task.checkCancellation()
            guard target.isActive else { throw Problem("The opened app is no longer in front.") }
            let names = await NameWatch.now(target.processIdentifier, groups: groups)
            found = DirectWords.row(destination.row, in: names)
            if case .one = found { break }
        }
        // A large window takes longer to read than these names may. The click itself reads all of it, presses only what
        // one thing is called, and says when nothing is.
        let label: String? = switch found {
        case .one(let name): name
        case .none: DirectWords.name(destination.row)
        case .several: nil
        }
        try Task.checkCancellation()
        guard target.isActive else { throw Problem("The opened app is no longer in front.") }
        if let label {
            let click = "click \"\(label)\""
            let (batch, status) = try await invoke(preview(click, app))
            guard status == 0 else { throw Problem(batch) }
            var next = try Plan(request: click, batch: batch, app: app, bundle: id, said: request)
            next.route = route
            try Task.checkCancellation()
            guard target.isActive else { throw Problem("The opened app is no longer in front.") }
            if await runOrAsk(next, number: number, fallbackOnNotFound: true) != .notFound { return true }
        }
        guard agent != nil else { throw Problem("Opened \(app), but couldn't find that row.") }
        if direct, session.delegate() { startAgent(request, app: app, number: number, route: route) }
        else if session.ask(.offer(request, app: app, route: route)) {
            putQuestion("Ask the agent?", detail: "Opened \(app), but couldn't find that row.\n\(request)")
        }
        return true
    }

    private static let closeWarning = "Couldn't check whether it closed"
    private enum GoodTarget { case app(String, URL), row(Misheard) }

    private func searchable(_ front: NSRunningApplication) -> EarlyDestinations? {
        guard let rules = runner.seal.destinations, let app = front.localizedName, let bundle = front.bundleIdentifier,
              let file = front.bundleURL?.deletingPathExtension().lastPathComponent,
              ScreenNames.maySearch(app, file: file, bundle: bundle, rules: rules), front.isActive else { return nil }
        return rules
    }

    /// Check before reserving an aside, then check again with exclusive input.
    private func goodTarget(_ text: String, front: NSRunningApplication) async -> GoodTarget? {
        guard let rules = searchable(front), let app = front.localizedName, let bundle = front.bundleIdentifier,
              let name = SpecialName.good(text), !mouse, EarlyOpen.installed(text) == nil else { return nil }
        let names = await NameWatch.now(front.processIdentifier, groups: false)
        guard !Task.isCancelled, front.isActive, !names.contains(where: { Heard.words($0) == Heard.words(text) }) else { return nil }
        if let url = EarlyOpen.installed(name) {
            guard let id = Bundle(url: url)?.bundleIdentifier, ScreenNames.maySearch(name, file: name, bundle: id, rules: rules),
                  !names.contains(where: { Heard.words($0) == Heard.words(name) }) else { return nil }
            return .app(name, url)
        }
        guard let click = Misheard(text, app: app, bundle: bundle), click.isAmong(names) else { return nil }
        let rows = await NameWatch.now(front.processIdentifier, groups: false, rowsOnly: true)
        guard rows.filter({ $0.caseInsensitiveCompare(name) == .orderedSame }).count == 1 else { return nil }
        return .row(click)
    }

    private func special(_ text: String, front: NSRunningApplication, number: Int, aside: Bool) async throws -> RunResult {
        if !aside, let app = front.localizedName, DirectWords.otherWindow(text, app: app) || DirectWords.pointer(text) != nil {
            _ = try await runner.ready([])
            guard searchable(front) != nil else { throw Problem("Cannot do that in this app.") }
            if let place = DirectWords.pointer(text) {
                try await PointerMove.move(to: place, in: front)
                done("Moved the pointer to the \(place).", as: .done, number: number)
            } else {
                try await NamedWindow.raiseNext(in: front)
                done("Switched windows in \(app).", as: .done, number: number)
            }
            return .finished
        }
        if let name = SpecialName.close(text), let rules = searchable(front) {
            _ = try await runner.ready([])
            guard front.isActive, let verified = await NamedWindow.close(name, rules: rules) else { return .notFound }
            if !aside {
                done(verified ? "Closed the window in \(name)." : Self.closeWarning, as: verified ? .done : .failure, number: number)
            }
            return verified ? .finished : .uncertain
        }
        guard let target = await goodTarget(text, front: front), front.isActive else { return .notFound }
        try Task.checkCancellation()
        switch target {
        case let .app(name, url):
            _ = try await runner.ready([])
            try Task.checkCancellation()
            guard front.isActive else { return .notFound }
            let config = NSWorkspace.OpenConfiguration()
            config.promptsUserIfNeeded = false
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            if !aside { done("Opened \(name).", as: .done, number: number) }
            return .finished
        case let .row(click):
            return try await press(click, pid: front.processIdentifier, number: number, aside: aside) ? .finished : .notFound
        }
    }

    /// Presses the control whose name is all but the first word, when that word may be a misheard “click”. False when
    /// nothing was pressed, and the request goes on as it was heard.
    private func press(_ click: Misheard, pid: pid_t, number: Int, aside: Bool = false) async throws -> Bool {
        // Said again after a press that showed nothing: the agent can look.
        guard !click.plan.repeats(unproven) else { return false }
        let groups = !ScreenNames.hasMessages(app: click.plan.app, bundle: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier)
        guard click.isAmong(await NameWatch.now(pid, groups: groups)) else { return false }
        try Task.checkCancellation()
        panel.unsay()
        unproven = nil
        let (said, status) = try await invoke(click.arguments, Plan.clicking(mouse: false, trace: tracing, careful: carefulClicks))
        let (output, ways) = Plan.traced(said)
        ways.forEach { trace($0) }
        guard status != Plan.unfound else { return false }
        guard status == 0 else { throw Problem(output) }
        if Plan.unproven(output) { unproven = click.plan }
        pasted = click.plan.leavesPaste(pasted)
        if !aside { done(click.plan.report(output), as: .done, number: number) }
        return true
    }

    struct Previewed: Sendable {
        struct Envelope: Decodable { let batch: String; let policy: PauseRules? }
        let output: String
        let status: Int32
        let policy: PauseRules?

        init(output: String, status: Int32) {
            let result = status == 0 ? try? JSONDecoder().decode(Envelope.self, from: Data(output.utf8)) : nil
            self.output = result?.batch ?? output
            self.status = status
            policy = result?.policy
        }
    }

    /// The arguments that turn a request into its steps and send nothing.
    private func preview(_ request: String, _ app: String) -> [String] { [request, "--app", app, "--dry-run", "--by-sound"] }

    /// In the pause after these words: works out the steps, as `act` would first if they were the whole sentence. It sends,
    /// shows and asks nothing. `act` takes them only for the same words in the same app.
    private func plan(ahead text: String, hint: Bool = false) {
        guard !possiblePick(text) else { return }
        let complete = Plan.complete(text)
        let origin = utterances.last?.origin
        let candidate = opening
        let early = candidate?.opened == true ? candidate : nil
        guard let request = session.request(in: text), let front = early?.original ?? NSWorkspace.shared.frontmostApplication,
              let app = front.localizedName, !app.isEmpty else {
            trace("short pause declined: missing request or front")
            return hint ? hinted.drop() : planned.drop()
        }
        let key = PlanKey(request: request, app: app, bundle: front.bundleIdentifier ?? "", process: front.processIdentifier)
        (hint ? hinted : planned).begin(key) { [weak self] in
            guard let self else { return nil }
            let result: Previewed
            if !hint, let known = await hinted.take(key) {
                result = known
                trace("pause dry run reused")
            } else {
                guard !Task.isCancelled else { return nil }
                trace("pause dry run started")
                var environment = voiceEnvironment
                environment["WRANGLE_VOICE_PAUSE"] = "1"
                guard let child = try? await runner.ready(["do"] + preview(request, app), environment),
                      let (output, status) = try? await Self.finish(child) else {
                    trace("short pause declined: no preview")
                    return nil
                }
                trace("pause dry run finished")
                result = Previewed(output: output, status: status)
            }
            guard !Task.isCancelled else { return result }
            let (output, status) = (result.output, result.status)
            let open: () -> Void = { [weak self] in
                guard let self, let candidate, candidate === opening, candidate.original == front,
                      let policy = result.policy, earlyDecline == nil, !Task.isCancelled,
                      session.request(in: text) == request, case let .success(saved)? = kept,
                      Replay.command(request, kept: saved) == nil, saved.routine(named: request) == nil,
                      let plan = try? Plan(request: request, batch: output, app: app, bundle: front.bundleIdentifier ?? "") else { return }
                candidate.pause(plan, heard: text, policy: policy) { [weak self] in
                    guard let self, earlyDecline == nil, candidate === opening,
                          let (_, code) = try? await invoke(plan.arguments, expected: plan.batch) else { return false }
                    return code == 0
                }
            }
            if hint {
                if status == 0 { ear.hintedOpening(text, open) }
                return result
            }
            ear.whenSettled(open: open) { [weak self] in
                guard let self else { return }
                if let reason = earlyDecline { trace("short pause declined: \(reason)") }
                else if status == 0, complete, !Task.isCancelled, candidate?.opened != true, front.isActive,
                   session.request(in: text) == request, case let .success(saved)? = kept,
                   Replay.command(request, kept: saved) == nil, saved.routine(named: request) == nil,
                   let plan = try? Plan(request: request, batch: output, app: app, bundle: front.bundleIdentifier ?? ""),
                   plan.shortPause || plan.shortScroll(text), plan.namedDestination.map({ name in
                       guard let url = EarlyOpen.installed(name), let bundle = Bundle(url: url)?.bundleIdentifier else { return false }
                       return runner.seal.destinations?.allows(name, bundle: bundle) == true
                   }) ?? true {
                    if ear.shorten(text) { trace("short pause taken") }
                    else { trace("short pause declined: no longer quiet or ready") }
                } else if early != nil { trace("short pause declined: already opened") }
                else if status != 0 { trace("short pause declined: no local plan") }
                else if !complete { trace("short pause declined: punctuation") }
                else if Task.isCancelled || !front.isActive { trace("short pause declined: context changed") }
                else { trace("short pause declined: ineligible plan or saved command") }
            }
            if status == 2, early == nil, !Task.isCancelled, session.request(in: text) == request {
                if let source = await origin?.value, !Task.isCancelled { think(request, app: app, key: key, route: AgentRoute([source])) }
            }
            return result
        }
    }

    // Only a fresh process is disposable. Never replace an existing conversation, or guess at a saved command.
    private func think(_ request: String, app: String, key: PlanKey, route: AgentRoute) {
        guard thinkAhead, direct, !dry, let agent, agentProcess == nil, agentRequest == nil,
              attempts < 2, thinking == nil, case let .success(saved)? = kept,
              Replay.command(request, kept: saved) == nil, saved.routine(named: request) == nil,
              Replay.clickTarget(request) == nil, frontKey(request) == key else { return }
        attempts += 1
        do {
            try launchAgent(agent)
            thinking = key
            tell(.think(request, app: app, route: route))
        } catch { discardThought() }
    }

    private func frontKey(_ text: String) -> PlanKey? {
        guard let front = NSWorkspace.shared.frontmostApplication, let app = front.localizedName else { return nil }
        return PlanKey(request: text, app: app, bundle: front.bundleIdentifier ?? "", process: front.processIdentifier)
    }

    private func validateThought(_ text: String) {
        if let thinking, frontKey(text) != thinking { discardThought() }
    }

    private func discardThought() {
        if thinking != nil { endAgent() }
    }

    enum RunResult { case finished, clickedInstead, notFound, uncertain }

    @discardableResult
    func runOrAsk(_ plan: Plan, number: Int, fallbackOnNotFound: Bool = false) async -> RunResult {
        // Only the kinds of data on the clipboard are looked at, never what it holds.
        let secret = plan.pastes && Risk.secret((NSPasteboard.general.types ?? []).map(\.rawValue))
        guard plan.asks(secretClipboard: secret, pasted: pasted) else {
            return await run(plan, number: number, fallbackOnNotFound: fallbackOnNotFound)
        }
        guard session.ask(.plan(plan)) else { return .finished }
        putQuestion(plan.summary, detail: secret ? "In \(plan.app). The clipboard holds something marked secret, such as a password." : "In \(plan.app)")
        if !dry, !carefulClicks, plan.windowTarget == nil, plan.preparesClick {
            preparedPlan = PreparedPlan(plan, runner: runner) { [weak self] in
                guard let self else { return false }
                let (batch, code) = try await self.invoke(self.preview(plan.request, plan.app), expected: plan.batch)
                return plan.checkedPreview(batch, status: code)
            }
        }
        return .finished
    }

    @discardableResult
    private func run(_ plan: Plan, allowing: [String] = [], number: Int, fallbackOnNotFound: Bool = false,
                     prepared: PreparedPlan? = nil, aside: Bool = false) async -> RunResult {
        defer { prepared?.cancel() }
        // Never in the way of a click.
        panel.unsay()
        panel.show(.working, plan.request)
        do {
            // Read beside the press, never before it: a click waits for nothing else.
            let beforeSiteTask = dry ? nil : FrontSiteRead.start()
            var clicking = Plan.clicking(mouse: mouse || plan.repeats(unproven), trace: tracing, careful: carefulClicks)
            if let pid = plan.openedPID { clicking["WRANGLE_VOICE_OPENED_PID"] = String(pid) }
            if let target = plan.windowTarget { clicking["WRANGLE_VOICE_WINDOW"] = target }
            // A missed app name gets the same single read as a spoken click,
            // but an empty list keeps the exact-name fallback in this window.
            if plan.screenFallback, allowing.isEmpty { clicking["WRANGLE_VOICE_WINDOWS"] = "" }
            if plan.spokenClick, allowing.isEmpty, let rules = runner.seal.destinations {
                let allowed = NSWorkspace.shared.runningApplications.compactMap { app -> String? in
                    guard app.activationPolicy == .regular, !app.isHidden, let name = app.localizedName,
                          let bundle = app.bundleIdentifier, let file = app.bundleURL?.deletingPathExtension().lastPathComponent,
                          ScreenNames.maySearch(name, file: file, bundle: bundle, rules: rules) else { return nil }
                    return String(app.processIdentifier)
                }
                clicking["WRANGLE_VOICE_WINDOWS"] = allowed.joined(separator: ",")
            }
            unproven = nil
            if !fallbackOnNotFound, prepared == nil, plan.checksScreenNames(installed: { NSWorkspace.shared.fullPath(forApplication: $0) != nil }),
               let front = NSWorkspace.shared.frontmostApplication,
               front.localizedName == plan.app, front.bundleIdentifier == plan.bundle {
                let groups = !ScreenNames.hasMessages(app: plan.app, bundle: plan.bundle)
                let names = await NameWatch.now(front.processIdentifier, groups: groups)
                try Task.checkCancellation()
                if let click = plan.control(in: names) {
                    try await clickInstead(click, of: plan, number: number)
                    return .finished
                }
            }
            var released: (String, Int32)?
            if let prepared {
                // The planner ran beside preparation. Check the seal again at release.
                _ = try await runner.ready([])
                guard try await prepared.preview.value, number == current, prepared.plan == plan,
                      prepared.sameWindow else {
                    throw Problem("The plan or app changed. Nothing was clicked.")
                }
                released = try await prepared.release()
                // Not in this window, so nothing was pressed: the ordinary click also looks at the others.
                let elsewhere = plan.spokenClick && released?.1 == Plan.unfound
                if released == nil || elsewhere || released.map({ Plan.retryPrepared($0.0, status: $0.1) }) == true {
                    guard number == current, prepared.sameWindow else {
                        throw Problem("The window changed. Nothing was clicked.")
                    }
                    released = nil
                }
            }
            let (said, status) = if let released { released } else {
                try await invoke(plan.arguments(allowing: allowing), expected: plan.batch, clicking)
            }
            let warning = said.split(separator: "\n").first.flatMap { $0.hasPrefix("Voice links and aliases disabled:") ? String($0) : nil }
            let (output, ways) = Plan.traced(warning == nil ? said : String(said.drop(while: { $0 != "\n" }).dropFirst()))
            ways.forEach { trace($0) }
            if status == 9, plan.spokenClick, let line = output.split(separator: "\n").last,
               line.hasPrefix("voice-window "), let pid = line.dropFirst("voice-window ".count).split(separator: ":").first.flatMap({ pid_t($0) }),
               let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier == pid,
               let name = front.localizedName, let bundle = front.bundleIdentifier,
               runner.seal.destinations?.allows(name, bundle: bundle) == true {
                // Recompute risk for the new app. Never carry a confirmation or hand this window to the agent.
                var next = try Plan(request: plan.request, batch: plan.batch, app: name, bundle: bundle)
                next.route = plan.route
                next.windowTarget = String(line.dropFirst("voice-window ".count))
                if aside {
                    guard next.asideAction != nil else { return .notFound }
                    return await run(next, number: number, fallbackOnNotFound: true, aside: true)
                }
                if await runOrAsk(next, number: number, fallbackOnNotFound: true) == .notFound {
                    throw Problem("The named control is no longer there. Nothing was clicked.")
                }
                return .finished
            }
            if Plan.unproven(output) { unproven = plan }
            if aside, status == Plan.noApp, allowing.isEmpty, let click = plan.clickInstead {
                return try await clickInstead(click, of: plan, number: number, aside: true)
            }
            if fallbackOnNotFound, allowing.isEmpty, status == Plan.unfound || status == Plan.noApp { return .notFound }
            if aside {
                if status == Plan.asks { return .notFound }
                guard status == 0 else { trace("unconfirmed local step: \(status)"); return .uncertain }
                pasted = plan.leavesPaste(pasted)
                return .finished
            }
            if status == Plan.asks, let reasons = Plan.reasons(output) {
                guard session.ask(.waive(plan, reasons)) else { return .finished }
                putQuestion(plan.summary, detail: brief("Why ask: " + reasons.joined(separator: "; "), lines: 4))
                return .finished
            }
            if status == Plan.noApp, !dry, allowing.isEmpty {
                if let click = plan.clickInstead {
                    trace("no app has that name, so looking on the screen")
                    try await clickInstead(click, of: plan, number: number)
                    return .finished
                }
                if agent != nil, direct, session.delegate() {
                    trace("no app has that name, so to the agent")
                    startAgent(plan.said, app: plan.app, number: number, route: plan.route)
                    return .finished
                }
            }
            // As for a request without a local plan, offer the agent only when no press was attempted.
            if status == Plan.unfound, plan.offersAgent, agent != nil, !direct, !dry, allowing.isEmpty,
               plan.said == brief(plan.said, lines: 3, characters: 300), session.ask(.offer(plan.said, app: plan.app, route: plan.route)) {
                putQuestion("Ask the agent?", detail: "“\(plan.said)”\nIt looks at \(plan.app) and acts there.")
                return .finished
            }
            // Never after a yes: that was to one button in one dialog, and the agent was not asked for.
            if agent != nil, !dry, allowing.isEmpty, Plan.handsOver(status, direct: direct), session.delegate() {
                trace("not found on the screen, so to the agent: \(output.split(separator: "\n").first ?? "")")
                startAgent(plan.said, app: plan.app, number: number, sounds: Plan.sounds(output), route: plan.route)
                return .finished
            }
            guard status == 0 else { throw Problem(Plan.failure(output)) }
            pasted = plan.leavesPaste(pasted)
            if dry {
                done(plan.report(output), as: .done, number: number)
                return .finished
            }
            let front = NSWorkspace.shared.frontmostApplication
            if let front, number == current,
               plan.completedOpening(app: front.localizedName ?? "", bundle: front.bundleIdentifier ?? "",
                                     browsers: runner.seal.destinations?.browsers ?? []) {
                completedOpening = (number, Heard.words(plan.request), front)
            }
            session.scrolled(plan, bundle: front?.bundleIdentifier ?? plan.bundle)
            let end = ReplayEnd(app: front?.localizedName ?? plan.app,
                                bundle: front?.bundleIdentifier ?? plan.bundle, site: "")
            let endSiteTask = FrontSiteRead.start()
            let finishedNumber = number
            let finishedPlan = plan
            if let warning, !warnedAboutLinks {
                warnedAboutLinks = true
                done(warning, as: .done, number: number)
            } else {
                done(plan.report(output), as: .done, number: number)
            }
            Task { [weak self] in
                let beforeSite = await beforeSiteTask?.value ?? ""
                let endSite = await endSiteTask.value
                guard let self, finishedNumber == self.current, self.session.active else { return }
                let known = ReplayEnd(app: end.app, bundle: end.bundle, site: endSite)
                self.replayState.finished(Replay.lastGood(from: finishedPlan, output: output,
                                                          beforeSite: beforeSite, end: known))
            }
            return .finished
        } catch {
            if aside { return .uncertain }
            if !Task.isCancelled { done(error.localizedDescription, as: .failure, number: number) }
            return .finished
        }
    }

    /// What was no app's name may be a link or a button: a click like any other, with the same questions.
    @discardableResult
    private func clickInstead(_ request: String, of opening: Plan, number: Int, aside: Bool = false) async throws -> RunResult {
        let (batch, status) = try await invoke(preview(request, opening.app))
        try Task.checkCancellation()
        guard status == 0 else { throw Problem(batch) }
        let click = try opening.clicking(request, batch: batch)
        if aside {
            guard click.asideAction == "click", agentRequest?.number == number, !session.micBusy else { return .notFound }
            let result = await run(click, number: number, fallbackOnNotFound: true, aside: true)
            return result == .finished ? .clickedInstead : result
        }
        return await runOrAsk(click, number: number)
    }

    private func resolve(_ ask: Ask, yes: Bool) {
        let number = current
        switch ask {
        case let .agent(id):
            tell(.answer(id, yes: yes))
            showAgent(yes ? "Allowed: that one step" : "Not allowed")
        case let .plan(plan):
            let prepared = preparedPlan
            preparedPlan = nil
            if yes {
                jobs.start { [weak self] in _ = await self?.run(plan, number: number, prepared: prepared) }
            } else {
                prepared?.cancel()
                done("Not done.", as: .done, number: number)
            }
        case let .waive(plan, reasons):
            if yes { jobs.start { [weak self] in _ = await self?.run(plan, allowing: reasons, number: number) } } else { done("Not done.", as: .done, number: number) }
        case let .offer(request, app, route):
            if yes { startAgent(request, app: app, number: number, route: route) } else { done("Not sent to the agent.", as: .done, number: number) }
        case let .desk(id):
            let question = deskQuestions.removeValue(forKey: id)
            let waiting = yes ? question.map(desk.send) : nil
            if session.phase == .listening { done(waiting ?? "Nothing was sent.", as: .done, number: number) }
        case let .save(card):
            if yes {
                jobs.start { [weak self] in await self?.save(card, number: number) }
            } else {
                done("Not saved.", as: .done, number: number)
            }
        case .forgetEverything:
            if yes {
                jobs.start { [weak self] in await self?.forgetEverythingConfirmed(number: number) }
            } else {
                done("Not forgotten.", as: .done, number: number)
            }
        }
    }

    // MARK: The model for the next request

    private func possiblePick(_ text: String) -> Bool { agent != nil && picker.list.possibleCommand(text) }

    /// The settings may have changed since the last session. Reading them starts a program, so it never keeps the
    /// microphone waiting; until it has ended the last list holds, and the agent checks every pick again.
    private func refreshModels() {
        guard agent != nil else { return }
        let runner = runner
        Task { [weak self] in
            let read = await Task.detached { Result { try ModelList.current(runner) } }.value
            guard let self, let warning = loadModels(read), session.active else { return }
            note(warning, as: .failure)
        }
    }

    private func loadModels(_ read: Result<ModelList, any Error>? = nil) -> String? {
        do {
            let list = try read?.get() ?? ModelList.current(runner)
            do {
                picker.update(list, choice: try modelStore.load(list))
            } catch {
                picker.update(list, choice: .automatic)
                try? modelStore.save(.automatic)
                return error.localizedDescription
            }
            return nil
        } catch {
            picker.update(ModelList(), choice: .automatic)
            return error.localizedDescription
        }
    }

    private func chooseModel(_ choice: ModelChoice) {
        var message = "AI for the next request: \(picker.list.name(choice))"
        do {
            try modelStore.save(choice)
            planned.drop()
            hinted.drop()
            if choice != picker.choice {
                picker.update(picker.list, choice: choice)
                // Never reuse pi history or a draft after a change, even if the user changes back.
                if agentRequest == nil { endAgent() } else { retireAgent = true }
            } else { discardThought() }
        } catch { message = error.localizedDescription }
        switch session.phase {
        case .question: questionNote = message; showQuestion()
        case .working(.agent): showAgent(notice: message)
        case .working, .stopping: panel.show(.working, message)
        case .idle, .listening: note(message, as: .done)
        }
    }

    // MARK: The agent

    /// `sounds`: names on the screen that sound like what was to be clicked.
    private func startAgent(_ request: String, app: String, number: Int, sounds: [String] = [], route: AgentRoute = AgentRoute()) {
        guard let agent, !dry else { return }
        steps = []
        // What was heard stays in view: with --agent-direct this is the first sight of it.
        panel.show(.agent, brief(request, lines: 3, characters: 300))
        do {
            try send(Request(number: number, text: request, app: app, sounds: sounds, route: route), to: agent)
            apply(session.agentStarted())
        } catch {
            done(error.localizedDescription, as: .failure, number: number)
        }
    }

    /// A crashed or timed-out agent is started again for the next sentence.
    private func send(_ request: Request, to agent: String) throws {
        validateThought(request.text)
        thinking = nil
        if agentProcess?.isRunning != true { try launchAgent(agent) }
        agentRequest = request
        tell(.request(request.number, request.text, app: request.app, sounds: request.sounds, route: request.route))
    }

    func tell(_ reply: AgentReply) {
        try? agentInput?.write(contentsOf: Data(reply.line.utf8))
    }

    func launchAgent(_ model: String) throws {
        let output = Pipe(), input = Pipe()
        // A single retry after a crash still belongs to the running request.
        if agentRequest == nil { launchedChoice = picker.choice }
        modelLabel = ""
        let child = try runner.command(["agent", "--session"] + launchedChoice.arguments(default: model),
                                       Plan.clicking(mouse: mouse, trace: false, careful: carefulClicks).merging(["WRANGLE_PI": runner.seal.pi]) { $1 })
        child.standardInput = input
        // The protocol is its stdout alone: pi's stderr, which it inherits, could forge a line.
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try child.run()
        agentProcess = child
        agentProblem = nil
        agentInput = input.fileHandleForWriting
        Task { [weak self] in
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    guard let self, self.agentProcess === child else { return }
                    self.heard(AgentMessage.addressed(line))
                }
            } catch {}
            await Task.detached { child.waitUntilExit() }.value
            guard let self, self.agentProcess === child else { return }
            self.agentProcess = nil
            self.agentInput = nil
            guard var request = self.agentRequest else { return }
            // It was already on its way out (out of time, or pi crashed) and never read this sentence: a new one does.
            if self.agentProblem == nil, !request.known, !request.again, request.mayStartAgain,
                self.session.phase == .working(.agent) {
                request.again = true
                self.trace("the agent was gone; starting another")
                if (try? self.send(request, to: model)) != nil {
                    self.apply(self.session.agentStarted())
                    return
                }
            }
            self.agentFinished(AgentEnd(text: self.agentProblem ?? "The agent stopped", status: 1))
        }
    }

    private struct AgentEnd {
        let text: String
        let status: Int32
        var ran: RawJSON? = nil
        var end: RawJSON? = nil
        var replayed = false
        var repaired = false
    }

    /// Only what is about the request at work counts; a question for an older one is a no.
    private func heard(_ line: (request: Int?, message: AgentMessage)) {
        if case let .unavailable(id) = line.message, launchedChoice == .pick(id), picker.choice == launchedChoice {
            picker.update(picker.list, choice: .automatic)
            try? modelStore.save(.automatic)
            retireAgent = true
        }
        guard let request = line.request, request == agentRequest?.number else {
            // About no request at all: the agent could not start, and ends now. Shown once it has.
            if line.request == nil, case let .failed(text) = line.message, !text.isEmpty { agentProblem = text }
            trace("ignored, not about this request: (request: \(String(describing: line.request)), message: \(line.message.forTrace))")
            if case let .ask(id, _, _) = line.message { tell(.answer(id, yes: false)) }
            return
        }
        agentRequest?.known = true
        if let ended = hear(line.message) { agentFinished(ended) }
    }

    /// The agent's request has ended. An empty answer: the sentence was not for it, and nothing is shown.
    private func agentFinished(_ ended: AgentEnd) {
        guard let number = agentRequest?.number else { return }
        let request = agentRequest
        let skipped = awaitingReceipt + followUps.dropFirst(runningAside ? 1 : 0).map { $0.0 }
        var notices = skipped.map { "Skipped: \(brief($0, lines: 1, characters: 120))" }
        if runningAside { notices.insert("A local step may have run. Check before repeating it.", at: 0) }
        awaitingReceipt.removeAll()
        runningAside = false
        if !followUps.isEmpty {
            jobs.work?.cancel()
            leaving = jobs.work
            followUps.removeAll()
        }
        agentRequest = nil
        let label = modelLabel
        if retireAgent { endAgent() }
        let text = ended.text, status = ended.status
        let asked = request?.click
        // What it drew stays for the user to look at while they read the answer that points to it.
        if !Drawing.stays(after: session.phase, failed: status != 0, answer: text) { overlay.clear() }
        if case .stopping = session.phase {
            if status == 0, !text.isEmpty { finishedAnyway = text }
            return
        }
        var hint = ""
        if status == 0, let ran = ended.ran, let end = ended.end, let request {
            replayState.finished(LastGood(request: request.text, ran: ran, end: end))
            if ended.repaired, let name = request.replayName {
                replayState.repaired(name)
                hint = Replay.saveNewWayHint
            } else if !ended.replayed, request.replayName == nil, let asked,
                      let button = Replay.buttonCandidate(asked: asked, ran: ran) {
                replayState.foundButton(button)
                hint = Replay.buttonHint(asked)
            }
        } else if status != 0 {
            replayState.failed()
        }
        let said = text.replacingOccurrences(of: "this terminal", with: "Wrangle Voice")
        let heading = notices.first ?? (label.isEmpty || said.isEmpty ? "" : "Agent · \(label)")
        let note = (notices.dropFirst() + [hint]).joined(separator: "\n")
        let answer = Said(agent: said, heading: heading, failed: status != 0, note: note) ?? Said(result: heading)
        done(answer, number: number, reply: status == 0 ? text : nil)
    }

    /// One line from the agent. Its own words only ever reach the panel marked as the agent's.
    private func hear(_ message: AgentMessage) -> AgentEnd? {
        // A stop can discard the answer before it reaches done().
        trace("agent says \(message.forTrace)")
        switch message {
        case .model(let name):
            modelLabel = brief(name, lines: 1, characters: 60)
            showAgent()
        case .unavailable: break
        case .step(let text), .other(let text):
            // Never up while the agent clicks: it could stand in the way of the click.
            if Drawing.clears(step: text) { overlay.clear(); panel.unsay() }
            steps.append(brief(text, characters: 440))
            while steps.count > 3 || steps.joined(separator: "\n").count > 450 { steps.removeFirst() }
            showAgent()
        case let .ask(id, question, detail):
            guard session.ask(.agent(id)) else { tell(.answer(id, yes: false)); return nil }
            putQuestion(question, detail: detail)
        case let .draw(marks, avoid):
            // Only while the agent plainly works: never with a question or a correction up.
            if session.phase == .working(.agent) {
                let drawn = overlay.show(marks, avoiding: avoid, panel: panel.isVisible ? panel.frame : .zero)
                trace("drew \(drawn) of \(marks.count)")
            }
        case .ready(let id): granted = id
        case .received: if !awaitingReceipt.isEmpty { awaitingReceipt.removeFirst() }
        case .problem: break
        case let .done(text, ran, end, replayed, repaired):
            return AgentEnd(text: text, status: 0, ran: ran, end: end, replayed: replayed, repaired: repaired)
        case let .failed(text): return AgentEnd(text: text, status: 1)
        }
        return nil
    }

    private var voiceEnvironment: [String: String] {
        ["WRANGLE_VOICE_INPUT": String(lastInput.timeIntervalSince1970)]
    }

    private func invoke(_ args: [String], expected: String? = nil, _ extra: [String: String] = [:]) async throws -> (String, Int32) {
        try Task.checkCancellation()
        var environment = extra.merging(voiceEnvironment) { $1 }
        environment["WRANGLE_VOICE_EXPECTED_BATCH"] = expected
        let child = try await runner.ready(["do"] + args, environment)
        defer { if local === child { local = nil } }
        return try await Self.finish(child) { self.local = child }
    }

    /// Starts it, and waits for what it says and its exit status.
    private static func finish(_ child: Process, started: () -> Void = {}) async throws -> (String, Int32) {
        let pipe = Pipe()
        child.standardOutput = pipe; child.standardError = pipe
        child.standardInput = FileHandle.nullDevice
        try child.run()
        started()
        defer { end(child) }
        // Given up, as by “stop”, nobody waits for it to finish by itself.
        let data = await withTaskCancellationHandler {
            let data = await Task.detached { pipe.fileHandleForReading.readDataToEndOfFile() }.value
            await Task.detached { child.waitUntilExit() }.value
            return data
        } onCancel: {
            Task { @MainActor in end(child) }
        }
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        try Task.checkCancellation()
        // The tool that acts calls its caller a terminal; here the permission belongs to this app.
        let said = output.replacingOccurrences(of: "this terminal", with: "Wrangle Voice")
        let status = child.terminationStatus
        return (status == 0 ? output : said.isEmpty ? "Exit \(status)" : said, status)
    }
}
