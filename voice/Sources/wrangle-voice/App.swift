import AppKit
import ApplicationServices
import FluidAudio
import VoiceCore

@MainActor
final class App: NSObject {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let panel = Panel()
    /// The agent's drawing, gone on the next request, when the agent acts and whenever a question is up.
    private let overlay = Overlay()
    private let hotKeys = HotKeys()
    private let ear = Ear()
    private var session = Session()
    private var ticker, timer: Task<Void, Never>?
    /// The agent's run and any other job, apart, so a stop reaches both.
    private let jobs = Jobs()
    /// A running `wrangle do`, and the agent.
    private var local, agentProcess: Process?
    /// What the app tells the agent.
    private var agentInput: FileHandle?
    /// The request now being worked on. Whatever reports for an older one is ignored.
    private var current = 0
    private var steps = [String]()
    /// The last thing done or said, shown under "Listening".
    private var lastResult = ""
    private var lastStyle = Panel.Style.listening
    private var deskQuestions = [Int: Agents.Question]()
    private var deskAsked = 0
    private let ruby, wrangle, chord: String
    private let heard: String?
    private let feed: [Feed]?
    private var audio = [String: [Float]]()
    private let dry: Bool
    private let direct: Bool
    private let agent: (pi: String, path: String, model: String)?
    /// Questions to the user's named agent sessions (AgentDesk.swift).
    private let desk: AgentDesk

    init(_ args: [String]) throws {
        var options = Agents.Options()
        let args = try options.take(args)
        guard args.count >= 6, args[0] == "--ruby", args[2] == "--wrangle", args[4] == "--key" else {
            throw Problem("Start with wrangle voice")
        }
        ruby = args[1]; wrangle = args[3]; chord = args[5]
        var rest = args.dropFirst(6)
        dry = rest.first == "--dry-run"
        if dry { rest.removeFirst() }
        if !dry, rest.first == "--agent", rest.count >= 4 {
            rest.removeFirst()
            agent = (rest.removeFirst(), rest.removeFirst(), rest.removeFirst())
        } else { agent = nil }
        direct = agent != nil && rest.first == "--agent-direct"
        if direct { rest.removeFirst() }
        var heard: String?
        var feed: [Feed]?
        while rest.count >= 2, let flag = rest.first, ["--heard", "--audio"].contains(flag) {
            rest.removeFirst()
            let value = rest.removeFirst()
            if flag == "--heard" { heard = value } else { feed = try Feed.parse(value) }
        }
        guard rest.isEmpty, heard == nil || feed == nil else { throw Problem("Invalid voice arguments") }
        self.heard = heard
        self.feed = feed
        desk = AgentDesk(ruby: ruby, wrangle: wrangle, chord: chord, dry: dry, options: options)
        super.init()
        // Read once, now: a file changed or swapped later is never heard.
        for case let .file(path) in feed ?? [] where audio[path] == nil {
            guard Feed.trusted(path) else { throw Problem("--audio \(path): only your own files, that no one else can change") }
            audio[path] = try AudioConverter().resampleAudioFile(path: path)
        }
    }

    func run() {
        // A reply to an agent that has just ended must not end this app.
        signal(SIGPIPE, SIG_IGN)
        status.button?.image = menuBarIcon()
        let menu = NSMenu()
        menu.addItem(withTitle: "\(keys(chord)) starts or ends a session" + (dry ? " (dry run)" : ""), action: nil,
                     keyEquivalent: "")
        menu.addItem(withTitle: "Say “stop” to stop an action, “stop listening” to end", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "End session", action: #selector(endSession), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q").target = self
        status.menu = menu
        hotKeys.change = { [weak self] down in if down { self?.toggle() } }
        hotKeys.cancel = { [weak self] in self?.escape() }
        panel.placed = { [weak self] frame in self?.overlay.avoid(panel: frame) }
        do { try hotKeys.install(chord) } catch { panel.show(.failure, error.localizedDescription) }
        Hearing.shared.announce = { [weak self] message, style in
            guard let self, Agents.mayAnnounce(session, asking: !deskQuestions.isEmpty) else { return }
            note(message, as: style)
        }
        connectEar()
        if heard == nil {
            Hearing.shared.warm()
            Ear.warm()
        }
        connectDesk()
        if !dry { askToControl() }
        // Fed words or audio: the session starts by itself.
        if heard != nil || feed != nil {
            Task {
                try? await Task.sleep(for: .seconds(1))
                if !session.active { toggle() }
            }
        }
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
        let missing = [trusted ? nil : "Accessibility", sees ? nil : "Screen & System Audio Recording"].compactMap { $0 }
        guard !missing.isEmpty else { return }
        note("Allow Wrangle Voice\nSystem Settings > Privacy & Security: \(missing.joined(separator: ", "))", as: .ask)
    }

    @objc private func quit() { desk.stop(); endSession(); NSApp.terminate(nil) }

    private func connectDesk() {
        desk.present = { [weak self] style, heading, detail, hint, seconds in
            guard let self else { return }
            timer?.cancel()
            panel.show(style, heading, detail: detail, hint: hint)
            guard let seconds else { return }
            timer = Task { [weak self] in
                try? await Task.sleep(for: seconds)
                guard let self, !Task.isCancelled else { return }
                if session.active { showListening() } else { panel.hide() }
            }
        }
        desk.dismiss = { [weak self] in
            guard let self else { return }
            if session.active { showListening() } else { panel.hide() }
        }
        desk.state = { [weak self] in (self?.session ?? Session(), self?.local != nil || self?.agentProcess != nil) }
        desk.escapeKey = { [weak self] _ in self?.refreshEscape() }
        desk.warm()
    }

    private func connectEar() {
        ear.started = { [weak self] in
            guard let self else { return }
            desk.hush()
            if let effect = session.speechStarted() { apply([effect]) }
            if session.phase == .listening { panel.show(.listening, "Listening…", hint: Hint.listening(chord)) }
        }
        ear.partial = { [weak self] text in
            guard let self, session.phase == .listening else { return }
            panel.show(.listening, text, hint: Hint.listening(chord))
        }
        ear.level = { [weak self] value in
            guard let self, session.active, session.phase == .listening else { return }
            panel.level(value)
        }
        ear.sentence = { [weak self] heard in self?.hear(heard) }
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
        overlay.clear()
        desk.hush()
        timer?.cancel()
        lastResult = ""
        panel.show(.listening, "Listening…", hint: Hint.listening(chord))
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                if let effect = session.tick() { apply([effect]) }
            }
        }
        if let heard {
            session.echoFree = false
            hear(Heard(heard, started: .now, ended: .now))
        } else if let feed {
            // Files have no speaker to echo the Mac.
            session.echoFree = true
            ear.files(feed, audio: audio) { [weak self] in self?.session ?? Session() }
        } else {
            Task {
                do {
                    let processed = try await ear.microphone()
                    guard session.active else { ear.stop(); return }
                    session.echoFree = processed
                    if !processed {
                        lastResult = "Voice processing is unavailable, so a spoken yes is off: questions can only be no."
                        lastStyle = .failure
                        showListening()
                    }
                } catch {
                    guard session.active else { return }
                    endSession()
                    note(error.localizedDescription, as: .failure)
                }
            }
        }
    }

    /// Ends the session and stops everything: actions, the agent, the microphone.
    @objc private func endSession() {
        let was = session.active
        session.end()
        ticker?.cancel(); ticker = nil
        ear.stop()
        stopAction()
        endAgent()
        deskQuestions = [:]
        overlay.clear()
        refreshEscape()
        if was { note("Session ended", as: .done) }
    }

    private func hear(_ heard: Heard) {
        let effects = session.heard(heard)
        apply(effects)
        if effects.isEmpty, session.phase == .listening { showListening() }
    }

    private func apply(_ effects: [Session.Effect]) {
        for effect in effects {
            switch effect {
            case .start: startSession()
            case .end: endSession(); return
            case let .act(text, answering):
                current += 1
                let number = current
                jobs.work = Task { await act(text, answering: answering, number: number) }
            case .stopAction:
                stopAction()
                done("Stopped", as: .done, number: current)
            case .hold: tell(.hold); showAgent("Holding: speak, or keep still")
            case .resume: tell(.resume); showAgent()
            case let .say(text): tell(.say(text)); showAgent("Correction: “\(brief(text, lines: 2, characters: 200))”")
            case let .answer(ask, yes): resolve(ask, yes: yes)
            }
        }
        refreshEscape()
    }

    /// Esc is taken only while something runs or a question is up, or the desk needs it.
    private func refreshEscape() {
        try? hotKeys.enableEscape(session.holdsEscape || desk.wantsEscape || Drawing.holdsEscape(session))
    }

    private func escape() {
        if let effect = session.escape() { apply([effect]); return }
        _ = desk.escape()
        refreshEscape()
    }

    /// Stops only what runs now.
    private func stopAction() {
        overlay.clear()
        jobs.cancel()
        tell(.stop)
        // TERM first: the Mac tool lets go of any key or button it holds. Whatever is left is killed.
        for case let child? in [local, agentProcess] where child.isRunning {
            child.terminate()
            let pid = child.processIdentifier
            Task {
                try? await Task.sleep(for: .seconds(2))
                if child.isRunning { kill(pid, SIGKILL) }
            }
        }
    }

    /// The agent process goes with the session.
    private func endAgent() {
        agentInput = nil
    }

    // MARK: The panel

    private func showListening() {
        guard session.active else { return }
        let style: Panel.Style = session.micBusy ? .failure : .listening
        let heading = session.micBusy ? "Paused: another app is using the microphone" : "Listening…"
        panel.show(style, heading, detail: lastResult, hint: Hint.listening(chord))
    }

    /// Something to say outside a session.
    private func note(_ message: String, as style: Panel.Style) {
        timer?.cancel()
        let parts = message.split(separator: "\n", maxSplits: 1).map(String.init)
        var heading = parts.first ?? message
        if style == .done, heading.hasPrefix("✓ ") { heading.removeFirst(2) }
        if session.active {
            lastResult = message
            lastStyle = style
            showListening()
            return
        }
        panel.show(style, heading, detail: parts.count > 1 ? parts[1] : "")
        timer = Task { [panel] in
            try? await Task.sleep(for: .seconds(style == .done ? 4 : 7))
            if !Task.isCancelled { panel.hide() }
        }
    }

    /// A request has ended: what came of it shows under "Listening".
    private func done(_ message: String, as style: Panel.Style, number: Int, reply: String? = nil) {
        guard number == current, session.active else { return }
        session.finished(reply: reply)
        let note = Hearing.shared.take()
        lastResult = [message, note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        lastStyle = style
        if session.question == nil { showListening() }
        refreshEscape()
        // Fed words: one request, then the session ends.
        if heard != nil {
            Task {
                try? await Task.sleep(for: .seconds(4))
                if session.phase == .listening { endSession() }
            }
        }
    }

    private func showQuestion(_ question: String, detail: String) {
        overlay.clear()
        panel.show(.ask, question, detail: detail, hint: Hint.question(echoFree: session.echoFree))
        refreshEscape()
    }

    private func showAgent(_ heading: String = "Agent at work") {
        guard session.phase == .working(.agent) || session.phase == .held(byUser: true)
            || session.phase == .held(byUser: false) else { return }
        panel.show(.agent, heading, detail: fromAgent(steps.joined(separator: "\n")), hint: Hint.working(chord))
    }

    // MARK: Requests

    private func act(_ request: String, answering: Bool, number: Int) async {
        overlay.clear()
        panel.show(.working, request, hint: Hint.working(chord))
        do {
            switch try await desk.take(request) {
            case .notMine: break
            case .handled: done("", as: .done, number: number); return
            case let .ask(question, heading, detail):
                deskAsked += 1
                deskQuestions[deskAsked] = question
                guard session.ask(.desk(deskAsked)) else { return }
                showQuestion(heading, detail: detail)
                return
            }
            try Task.checkCancellation()
            // Settled now, for every sentence, and named in any question: the run happens there, or not at all.
            guard let app = NSWorkspace.shared.frontmostApplication?.localizedName, !app.isEmpty else {
                throw Problem("Cannot tell which app is in front.")
            }
            if answering, agent != nil, session.delegate() {
                startAgent(request, app: app, number: number)
                return
            }
            let (batch, status) = try await invoke([request, "--app", app, "--dry-run"])
            try Task.checkCancellation()
            if status == 2, agent != nil, !dry {
                if direct, session.delegate() {
                    startAgent(request, app: app, number: number)
                    return
                }
                guard request == brief(request, lines: 3, characters: 300) else {
                    throw Problem("Too long to confirm. Try a shorter request.")
                }
                guard session.ask(.offer(request, app: app)) else { return }
                showQuestion("Ask the agent?", detail: "“\(request)”\nIt looks at \(app) and acts there.")
                return
            }
            guard status == 0 else { throw Problem(batch) }
            let plan = try Plan(request: request, batch: batch, app: app)
            if dry { done("Dry run, would:\n\(plan.summary)", as: .done, number: number); return }
            if plan.risky {
                guard session.ask(.plan(plan)) else { return }
                showQuestion(plan.summary, detail: "In \(app)")
                return
            }
            await run(plan, number: number)
        } catch {
            if !Task.isCancelled { done(error.localizedDescription, as: .failure, number: number) }
        }
    }

    private func run(_ plan: Plan, number: Int) async {
        panel.show(.working, plan.request, detail: "Running…", hint: Hint.working(chord))
        do {
            let (output, status) = try await invoke(plan.arguments, expected: plan.batch)
            guard status == 0 else { throw Problem(output) }
            done(plan.report(output), as: .done, number: number)
        } catch {
            if !Task.isCancelled { done(error.localizedDescription, as: .failure, number: number) }
        }
    }

    private func resolve(_ ask: Ask, yes: Bool) {
        let number = current
        switch ask {
        case let .agent(id):
            tell(.answer(id, yes: yes))
            showAgent(yes ? "Allowed: that one step" : "Not allowed")
        case let .plan(plan):
            if yes { jobs.work = Task { await run(plan, number: number) } } else { done("Not done.", as: .done, number: number) }
        case let .offer(request, app):
            if yes { startAgent(request, app: app, number: number) } else { done("Not sent to the agent.", as: .done, number: number) }
        case let .desk(id):
            let question = deskQuestions.removeValue(forKey: id)
            if yes, let question { desk.send(question) }
            if session.phase == .listening { done(yes ? "" : "Nothing was sent.", as: .done, number: number) }
        }
    }

    // MARK: The agent

    private func startAgent(_ request: String, app: String, number: Int) {
        jobs.agent = Task { await ask(request, app: app, number: number) }
    }

    private func tell(_ reply: AgentReply) {
        try? agentInput?.write(contentsOf: Data(reply.line.utf8))
    }

    private func ask(_ request: String, app: String, number: Int) async {
        guard let agent, !Task.isCancelled else { return }
        steps = []
        // What was heard stays in view: with --agent-direct this is the first sight of it.
        panel.show(.agent, "Asking the agent…", detail: "“\(brief(request, lines: 3, characters: 300))”",
                   hint: Hint.working(chord))
        do {
            let args = [request, "--app", app, "--protocol"] + (agent.model.isEmpty ? [] : ["--model", agent.model])
            let (output, status) = try await invoke(args, streaming: true)
            done("Agent\n" + fromAgent(output), as: status == 0 ? .agent : .failure, number: number, reply: output)
        } catch {
            if !Task.isCancelled { done(error.localizedDescription, as: .failure, number: number) }
        }
    }

    /// One line from the agent. Its own words only ever reach the panel marked as the agent's.
    private func hear(_ message: AgentMessage) -> (String, Int32)? {
        switch message {
        case .step(let text), .other(let text):
            // Never up while the agent clicks: it could stand in the way of the click.
            if Drawing.clears(step: text) { overlay.clear() }
            steps.append(brief(text, characters: 440))
            while steps.count > 3 || steps.joined(separator: "\n").count > 450 { steps.removeFirst() }
            showAgent()
        case let .ask(id, question, detail):
            guard session.ask(.agent(id)) else { tell(.answer(id, yes: false)); return nil }
            showQuestion(question, detail: detail)
        case let .draw(marks, avoid):
            // Only while the agent plainly works: never with a question or a correction up.
            if session.phase == .working(.agent) {
                overlay.show(marks, avoiding: avoid, panel: panel.isVisible ? panel.frame : .zero)
            }
        case .done(let text): return (text, 0)
        case .failed(let text): return (text, 1)
        }
        return nil
    }

    private func invoke(_ args: [String], expected: String? = nil, streaming: Bool = false) async throws -> (String, Int32) {
        let child = Process(), pipe = Pipe(), input = Pipe(), errors = Pipe()
        child.executableURL = URL(fileURLWithPath: ruby)
        child.arguments = [wrangle, streaming ? "agent" : "do"] + args
        var env = ProcessInfo.processInfo.environment
        if streaming, let agent {
            env["WRANGLE_PI"] = agent.pi
            env["PATH"] = agent.path
            child.standardInput = input
        }
        env["WRANGLE_VOICE_EXPECTED_BATCH"] = expected
        child.environment = env
        // The agent's protocol is its stdout alone: pi's stderr, which it inherits, could forge a line.
        child.standardOutput = pipe; child.standardError = streaming ? errors : pipe
        try child.run()
        if streaming { agentProcess = child; agentInput = input.fileHandleForWriting } else { local = child }
        defer {
            if child.isRunning { child.terminate() }
            if streaming {
                if agentProcess === child { agentProcess = nil; agentInput = nil }
            } else if local === child { local = nil }
        }
        var output: String
        if streaming {
            let said = Task.detached { errors.fileHandleForReading.readDataToEndOfFile() }
            var ended: (text: String, status: Int32)?
            for try await line in pipe.fileHandleForReading.bytes.lines {
                try Task.checkCancellation()
                if let (text, status) = hear(AgentMessage(line)) { ended = (text, status) }
            }
            let stderr = String(decoding: await said.value, as: UTF8.self)
            output = agentOutcome(ended: ended, stderr: ended == nil ? stderr : "", steps: steps).0
        } else {
            let data = await Task.detached { pipe.fileHandleForReading.readDataToEndOfFile() }.value
            output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        await Task.detached { child.waitUntilExit() }.value
        try Task.checkCancellation()
        // The tool that acts calls its caller a terminal; here the permission belongs to this app.
        let said = output.replacingOccurrences(of: "this terminal", with: "Wrangle Voice")
        let status = child.terminationStatus
        return (status == 0 ? output : said.isEmpty ? "Exit \(status)" : said, status)
    }
}
