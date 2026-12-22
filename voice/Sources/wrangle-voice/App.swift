import AppKit
import ApplicationServices
import VoiceCore

@MainActor
final class App: NSObject {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let panel = Panel()
    private let hotKeys = HotKeys()
    private var session = Session.idle
    private var mic: Microphone?
    private var recording: Task<String, Error>?
    private var work, timer, holding: Task<Void, Never>?
    private var process: Process?
    private let ruby, wrangle, chord: String
    private let heard: String?
    private let dry: Bool
    private let agent: (pi: String, path: String, model: String)?

    init(_ args: [String]) throws {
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
        guard rest.isEmpty || (rest.count == 2 && rest.first == "--heard") else { throw Problem("Invalid voice arguments") }
        heard = rest.last
        super.init()
    }

    func run() {
        status.button?.image = menuBarIcon()
        let menu = NSMenu()
        menu.addItem(withTitle: "Tap \(chord) to talk" + (dry ? " (dry run)" : ""), action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Stop", action: #selector(stop), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q").target = self
        status.menu = menu
        hotKeys.change = { [weak self] down in self?.key(down) }
        hotKeys.cancel = { [weak self] in self?.stop() }
        do { try hotKeys.install(chord) } catch { panel.show(.failure, error.localizedDescription) }
        Hearing.shared.announce = { [weak self] message, style in
            if self?.session == .idle { self?.finish(message, as: style) }
        }
        if heard == nil { Hearing.shared.warm() }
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

    @objc private func quit() { stop(); NSApp.terminate(nil) }

    @objc private func stop() {
        work?.cancel()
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
        try? hotKeys.enableEscape(false)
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
        timer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { panel.hide() }
        }
    }

    private func key(_ down: Bool) {
        let now = ContinuousClock.now
        if down {
            switch session.press(now: now) {
            case .listen: timer?.cancel(); listen()
            case .submit:
                timer?.cancel()
                try? hotKeys.enableEscape(false)
                mic?.finish()
                work = Task { await submit(nil) }
            case .stop: stop()
            case .none: break
            case .wait:
                // A tap answers; holding on means the user is speaking again.
                holding = Task {
                    try? await Task.sleep(for: Session.tap)
                    guard !Task.isCancelled, session.hold() else { return }
                    timer?.cancel()
                    listen()
                }
            }
            return
        }
        holding?.cancel()
        switch session.release(now: now) {
        case .confirmed(let plan):
            timer?.cancel()
            try? hotKeys.enableEscape(false)
            work = Task { await submit(plan) }
        case let .ask(request, app):
            timer?.cancel()
            try? hotKeys.enableEscape(false)
            work = Task { await ask(request, app: app) }
        case .dropped: stop()
        case .none: break
        }
    }

     private func listen() {
        do { try hotKeys.enableEscape(true) } catch { finish(error.localizedDescription, as: .failure); return }
        let hint = "Tap \(keys(chord)) to send  ·  esc to cancel"
        panel.show(.listening, "Listening…", hint: hint)
        timer = Task {
            try? await Task.sleep(for: Session.longest)
            if !Task.isCancelled, session == .listening { stop() }
        }
        guard heard == nil else { return }
        let microphone = Microphone()
        mic = microphone
        recording = Task { [self] in
            do {
                return try await microphone.listen { [weak self] text in
                    guard let self, self.mic === microphone, self.session == .listening else { return }
                    self.panel.show(.listening, text.isEmpty ? "Listening…" : text, hint: hint)
                } level: { [weak self] value in
                    guard let self, self.mic === microphone, self.session == .listening else { return }
                    self.panel.level(value)
                }
            } catch {
                if mic === microphone, session == .listening { finish(error.localizedDescription, as: .failure) }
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
                // Settled now and named in any question: the run happens there, or not at all.
                guard let app = NSWorkspace.shared.frontmostApplication?.localizedName, !app.isEmpty else {
                    throw Problem("Cannot tell which app is in front.")
                }
                panel.show(.working, request)
                let (batch, status) = try await invoke([request, "--app", app, "--dry-run"])
                if let deadline = session.fallback(request, app: app, status: status, enabled: agent != nil, dry: dry) {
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
        panel.show(.ask, question, detail: detail, hint: answers(chord))
        timer = Task {
            try? await Task.sleep(until: deadline, clock: .continuous)
            if !Task.isCancelled { stop() }
        }
    }

    private func ask(_ request: String, app: String) async {
        guard let agent, !Task.isCancelled else { return }
        panel.show(.agent, "Asking the agent…", hint: "Tap \(keys(chord)) to stop")
        do {
            let args = [request, "--app", app] + (agent.model.isEmpty ? [] : ["--model", agent.model])
            let (output, status) = try await invoke(args, streaming: true)
            finish("Agent\n" + fromAgent(output), as: status == 0 ? .agent : .failure)
        } catch {
            if !Task.isCancelled { finish(error.localizedDescription, as: .failure) }
        }
    }

    private func invoke(_ args: [String], expected: String? = nil, streaming: Bool = false) async throws -> (String, Int32) {
        let child = Process(), pipe = Pipe()
        child.executableURL = URL(fileURLWithPath: ruby)
        child.arguments = [wrangle, streaming ? "agent" : "do"] + args
        var env = ProcessInfo.processInfo.environment
        if streaming, let agent {
            env["WRANGLE_PI"] = agent.pi
            env["PATH"] = agent.path
        }
        env["WRANGLE_VOICE_EXPECTED_BATCH"] = expected
        child.environment = env
        child.standardOutput = pipe; child.standardError = pipe
        try child.run()
        process = child
        defer {
            if child.isRunning { child.terminate() }
            process = nil
        }
        let output: String
        if streaming {
            var recent = [String]()
            for try await line in pipe.fileHandleForReading.bytes.lines {
                try Task.checkCancellation()
                recent.append(brief(line, characters: 440))
                while recent.count > 3 || recent.joined(separator: "\n").count > 450 { recent.removeFirst() }
                panel.show(.agent, "Agent at work", detail: fromAgent(recent.joined(separator: "\n")),
                           hint: "Tap \(keys(chord)) to stop")
            }
            output = answer(recent)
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
