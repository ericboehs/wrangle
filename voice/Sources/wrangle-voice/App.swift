import AppKit
import ApplicationServices
import VoiceCore

@MainActor
final class App: NSObject {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let panel = Panel()
    /// The agent's drawing, gone on the next request, when the agent acts and whenever a question is up.
    private let overlay = Overlay()
    private let hotKeys = HotKeys()
    private var session = Session.idle
    private var mic: Microphone?
    private var recording: Task<String, Error>?
    private var timer, holding: Task<Void, Never>?
    /// The agent's run and any other job, apart: a correction never replaces the run, so stop reaches both.
    private let jobs = Jobs()
    private var process: Process?
    /// What the app tells a running `wrangle agent --protocol`.
    private var agentInput: FileHandle?
    private var question: Task<Void, Never>?
    private var steps = [String]()
    private let ruby, wrangle, chord: String
    private let heard: String?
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
        guard rest.isEmpty || (rest.count == 2 && rest.first == "--heard") else { throw Problem("Invalid voice arguments") }
        heard = rest.last
        desk = AgentDesk(ruby: ruby, wrangle: wrangle, chord: chord, dry: dry, options: options)
        super.init()
    }

    func run() {
        // A reply to an agent that has just ended must not end this app.
        signal(SIGPIPE, SIG_IGN)
        status.button?.image = menuBarIcon()
        let menu = NSMenu()
        menu.addItem(withTitle: "Tap \(chord) to talk" + (dry ? " (dry run)" : ""), action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Stop", action: #selector(stop), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q").target = self
        status.menu = menu
        hotKeys.change = { [weak self] down in self?.key(down) }
        hotKeys.cancel = { [weak self] in self?.escape() }
        panel.placed = { [weak self] frame in self?.overlay.avoid(panel: frame) }
        do { try hotKeys.install(chord) } catch { panel.show(.failure, error.localizedDescription) }
        Hearing.shared.announce = { [weak self] message, style in
            guard let self, Agents.mayAnnounce(session, asking: desk.asking) else { return }
            finish(message, as: style)
        }
        if heard == nil { Hearing.shared.warm() }
        connectDesk()
        if !dry { askToControl() }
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
        finish("Allow Wrangle Voice\nSystem Settings > Privacy & Security: \(missing.joined(separator: ", "))", as: .ask)
    }

    @objc private func quit() { desk.stop(); stop(); NSApp.terminate(nil) }

    private func connectDesk() {
        desk.present = { [weak self] style, heading, detail, hint, seconds in
            guard let self else { return }
            timer?.cancel()
            panel.show(style, heading, detail: detail, hint: hint)
            guard let seconds else { return }
            timer = Task { [panel] in
                try? await Task.sleep(for: seconds)
                if !Task.isCancelled { panel.hide() }
            }
        }
        desk.dismiss = { [weak self] in self?.finish("") }
        desk.state = { [weak self] in (self?.session ?? .idle, self?.process != nil) }
        desk.escapeKey = { [weak self] on in try? self?.hotKeys.enableEscape(on) }
        desk.warm()
    }

    @objc private func stop() {
        overlay.clear()
        tell(.stop)
        agentInput = nil
        question?.cancel()
        jobs.cancel()
        recording?.cancel()
        mic?.finish()
        // TERM first: the Mac tool lets go of any key or button it holds. Whatever is left is killed.
        if let process, process.isRunning {
            process.terminate()
            let pid = process.processIdentifier
            Task {
                try? await Task.sleep(for: .seconds(2))
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
        finish("")
    }

    // The first line is the heading, anything after it the detail.
    private func finish(_ message: String, as style: Panel.Style = .done) {
        timer?.cancel()
        question?.cancel()
        try? hotKeys.enableEscape(false)
        if case .correcting = session { recording?.cancel(); mic?.finish() }
        let seconds: Int
        if case .agent = session { seconds = 8 } else { seconds = style == .done ? 4 : 7 }
        session.cancel()
        mic = nil; recording = nil
        // Which recognizer was used, when it was not the one asked for.
        let note = Hearing.shared.take()
        guard !message.isEmpty || note != nil else { panel.hide(); return }
        let style = message.isEmpty ? .failure : style
        let parts = (message.isEmpty ? note ?? "" : [message, note].compactMap { $0 }.joined(separator: "\n"))
            .split(separator: "\n", maxSplits: 1).map(String.init)
        var heading = parts.first ?? message
        // The check mark is already the badge.
        if style == .done, heading.hasPrefix("✓ ") { heading.removeFirst(2) }
        panel.show(style, heading, detail: parts.count > 1 ? parts[1] : "")
        // The answer stays with the drawing it explains; Esc stays the user's: the drawing goes by itself.
        if Drawing.holdsEscape(session) { try? hotKeys.enableEscape(true) }
        timer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { panel.hide() }
        }
    }

    private func tell(_ reply: AgentReply) {
        try? agentInput?.write(contentsOf: Data(reply.line.utf8))
    }

    private func escape() {
        if session == .idle, desk.escape() { return }
        switch session.escape() {
        case .stop: stop()
        case .resume:
            dropMicrophone()
            tell(.resume)
            showAgent()
        case let .answer(id, yes):
            question?.cancel()
            tell(.answer(id, yes: yes))
            showAgent()
        }
    }

    private func dropMicrophone() {
        timer?.cancel()
        recording?.cancel()
        mic?.finish()
        mic = nil; recording = nil
    }

    private func showAgent() {
        guard case .agent = session else { return }
        panel.show(.agent, "Agent at work", detail: fromAgent(steps.joined(separator: "\n")), hint: agentHint(chord))
    }

    private func key(_ down: Bool) {
        let now = ContinuousClock.now
        if down {
            desk.hush()
            if session == .idle, desk.press() {
                // A tap sends on release; holding on drops the question and listens instead.
                holding = Task {
                    try? await Task.sleep(for: Session.tap)
                    guard !Task.isCancelled, desk.hold() else { return }
                    timer?.cancel()
                    if session.press(now: .now) == .listen { listen() }
                }
                return
            }
            let before = session
            switch session.press(now: now) {
            case .listen: timer?.cancel(); listen()
            case .correct:
                // Nothing more runs while the user speaks.
                tell(.hold)
                listen()
            case .say:
                timer?.cancel()
                mic?.finish()
                jobs.work = Task { await correct() }
            case .submit:
                timer?.cancel()
                try? hotKeys.enableEscape(false)
                mic?.finish()
                jobs.work = Task { await submit(nil) }
            case .stop: stop()
            case .none: break
            case .wait:
                // A tap answers; holding on means the user is speaking again.
                holding = Task {
                    try? await Task.sleep(for: Session.tap)
                    guard !Task.isCancelled, session.hold() else { return }
                    timer?.cancel()
                    // Speaking over the agent's question says no to that step.
                    if case let .question(id, _, _, _, _) = before {
                        question?.cancel()
                        tell(.answer(id, yes: false))
                        tell(.hold)
                    }
                    listen()
                }
            }
            return
        }
        holding?.cancel()
        if desk.release() { return }
        switch session.release(now: now) {
        case .confirmed(let plan):
            timer?.cancel()
            try? hotKeys.enableEscape(false)
            jobs.work = Task { await submit(plan) }
        case let .ask(request, app):
            timer?.cancel()
            try? hotKeys.enableEscape(false)
            jobs.agent = Task { await ask(request, app: app) }
        case let .answer(id, yes):
            question?.cancel()
            tell(.answer(id, yes: yes))
            showAgent()
        case .dropped: stop()
        case .none: break
        }
    }

     private func listen() {
        overlay.clear()
        desk.hush()
        do { try hotKeys.enableEscape(true) } catch { finish(error.localizedDescription, as: .failure); return }
        let correcting = session != .listening
        let hint = correcting ? correctionHint(chord) : "Tap \(keys(chord)) to send  ·  esc to cancel"
        let title = correcting ? "Your correction…" : "Listening…"
        panel.show(.listening, title, hint: hint)
        timer = Task {
            try? await Task.sleep(for: Session.longest)
            guard !Task.isCancelled, session.hearing else { return }
            if correcting { escape() } else { stop() }
        }
        guard heard == nil else { return }
        let microphone = Microphone()
        mic = microphone
        recording = Task { [self] in
            do {
                return try await microphone.listen { [weak self] text in
                    guard let self, self.mic === microphone, self.session.hearing else { return }
                    self.panel.show(.listening, text.isEmpty ? title : text, hint: hint)
                } level: { [weak self] value in
                    guard let self, self.mic === microphone, self.session.hearing else { return }
                    self.panel.level(value)
                }
            } catch {
                if mic === microphone, session == .listening { finish(error.localizedDescription, as: .failure) }
                if mic === microphone, case .correcting = session { escape() }
                throw error
            }
        }
    }

    private func submit(_ confirmed: Plan?) async {
        do {
            try Task.checkCancellation()
            let plan: Plan
            if let confirmed { plan = confirmed } else {
                let text: String
                if let heard { text = heard } else { text = try await recording?.value ?? "" }
                try Task.checkCancellation()
                let request = clean(text)
                guard !request.isEmpty else { finish(""); return }
                if try await desk.take(request) { session.cancel(); return }
                // Settled now and named in any question: the run happens there, or not at all.
                guard let app = NSWorkspace.shared.frontmostApplication?.localizedName, !app.isEmpty else {
                    throw Problem("Cannot tell which app is in front.")
                }
                panel.show(.working, request)
                let (batch, status) = try await invoke([request, "--app", app, "--dry-run"])
                if let deadline = session.fallback(request, app: app, status: status, enabled: agent != nil, dry: dry) {
                    if direct, session.delegate() {
                        jobs.agent = Task { await ask(request, app: app) }
                        return
                    }
                    guard request == brief(request, lines: 3, characters: 300) else {
                        throw Problem("Too long to confirm. Try a shorter request.")
                    }
                    try confirm("Ask the agent?", detail: "“\(request)”\nIt looks at \(app) and acts there.",
                                until: deadline)
                    return
                }
                guard status == 0 else { throw Problem(batch) }
                plan = try Plan(request: request, batch: batch, app: app)
                if dry { finish("Dry run, would:\n\(plan.summary)"); return }
                session.preview(plan)
                if case let .confirming(_, deadline) = session {
                    try confirm(plan.summary, detail: "In \(app)", until: deadline)
                    return
                }
            }
            panel.show(.working, plan.request, detail: "Running…")
            let (output, status) = try await invoke(plan.arguments, expected: plan.batch)
            guard status == 0 else { throw Problem(output) }
            finish(plan.report(output))
        } catch {
            if !Task.isCancelled { finish(error.localizedDescription, as: .failure) }
        }
    }

    private func confirm(_ question: String, detail: String, until deadline: ContinuousClock.Instant) throws {
        try hotKeys.enableEscape(true)
        overlay.clear()
        panel.show(.ask, question, detail: detail, hint: answers(chord))
        timer = Task {
            try? await Task.sleep(until: deadline, clock: .continuous)
            if !Task.isCancelled { stop() }
        }
    }

    /// The words of a correction count as said: the agent may type them and open sites they name.
    private func correct() async {
        let text = clean((try? await recording?.value) ?? heard ?? "")
        mic = nil; recording = nil
        // Always answered, whatever happened meanwhile: the agent holds until it hears say or resume.
        let sending = session.sent()
        if sending, !Task.isCancelled, isStop(text) { stop(); return }
        tell(text.isEmpty || !sending ? .resume : .say(text))
        guard !Task.isCancelled, case .agent = session else { return }
        try? hotKeys.enableEscape(true)
        showAgent()
    }

    private func ask(_ request: String, app: String) async {
        guard let agent, !Task.isCancelled else { return }
        try? hotKeys.enableEscape(true)
        steps = []
        // What was heard stays in view: with --agent-direct this is the first sight of it.
        panel.show(.agent, "Asking the agent…", detail: "“\(brief(request, lines: 3, characters: 300))”",
                   hint: agentHint(chord))
        do {
            let args = [request, "--app", app, "--protocol"] + (agent.model.isEmpty ? [] : ["--model", agent.model])
            let (output, status) = try await invoke(args, streaming: true)
            finish("Agent\n" + fromAgent(output), as: status == 0 ? .agent : .failure)
        } catch {
            if !Task.isCancelled { finish(error.localizedDescription, as: .failure) }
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
            guard session.ask(id) else { tell(.answer(id, yes: false)); return nil }
            timer?.cancel()
            overlay.clear()
            panel.show(.ask, question, detail: detail, hint: questionHint(chord))
            self.question = Task {
                try? await Task.sleep(for: Session.answerWait)
                guard !Task.isCancelled, session.expire(id) else { return }
                tell(.answer(id, yes: false))
                showAgent()
            }
        case let .draw(marks, avoid):
            // Only while the agent plainly works: never with a question or a correction up.
            if case .agent = session { overlay.show(marks, avoiding: avoid, panel: panel.isVisible ? panel.frame : .zero) }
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
        process = child
        if streaming { agentInput = input.fileHandleForWriting }
        defer {
            if child.isRunning { child.terminate() }
            process = nil
            if streaming { agentInput = nil }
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
