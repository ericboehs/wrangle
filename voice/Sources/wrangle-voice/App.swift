import AppKit
import ApplicationServices
import VoiceCore

private final class Panel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    private let label = NSTextField(wrappingLabelWithString: "")

    init() {
        super.init(contentRect: .zero, styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                   backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        label.font = .systemFont(ofSize: 16)
        contentView?.addSubview(label)
    }

    func show(_ message: String, failure: Bool = false) {
        label.stringValue = brief(message)
        label.textColor = failure ? .systemRed : .labelColor
        label.preferredMaxLayoutWidth = 480
        label.frame = NSRect(origin: NSPoint(x: 16, y: 16), size: label.fittingSize)
        setContentSize(NSSize(width: label.frame.width + 32, height: label.frame.height + 32))
        // Low on the screen, like dictation: the middle is where macOS asks its questions.
        if let area = NSScreen.main?.visibleFrame {
            setFrameOrigin(NSPoint(x: area.midX - frame.width / 2, y: area.minY + 40))
        }
        orderFrontRegardless()
    }
}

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
        status.button?.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Wrangle Voice")
        let menu = NSMenu()
        menu.addItem(withTitle: "Tap \(chord) to talk" + (dry ? " (dry run)" : ""), action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Stop", action: #selector(stop), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q").target = self
        status.menu = menu
        hotKeys.change = { [weak self] down in self?.key(down) }
        hotKeys.cancel = { [weak self] in self?.stop() }
        do { try hotKeys.install(chord) } catch { panel.show(error.localizedDescription, failure: true) }
        if !dry { askToControl() }
        NSApp.run()
    }

    // Asked at launch, so macOS lists the app in System Settings before the first request needs it.
    private func askToControl() {
        let prompt = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(prompt)
        let sees = CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
        let missing = [trusted ? nil : "Accessibility", sees ? nil : "Screen & System Audio Recording"].compactMap { $0 }
        guard !missing.isEmpty else { return }
        finish("Allow Wrangle Voice in System Settings > Privacy & Security: \(missing.joined(separator: ", "))",
               failure: false)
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

    private func finish(_ message: String, failure: Bool = false) {
        timer?.cancel()
        try? hotKeys.enableEscape(false)
        let seconds: Int
        if case .agent = session { seconds = 8 } else { seconds = failure ? 7 : 4 }
        session.cancel()
        mic = nil; recording = nil
        guard !message.isEmpty else { panel.orderOut(nil); return }
        panel.show(failure ? "Failed: \(message)" : message, failure: failure)
        timer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { panel.orderOut(nil) }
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
        do { try hotKeys.enableEscape(true) } catch { finish(error.localizedDescription, failure: true); return }
        let hint = "Listening… Tap \(chord) to send."
        panel.show(hint)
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
                    self.panel.show("\(hint)\n\(text)")
                }
            } catch {
                if mic === microphone, session == .listening { finish(error.localizedDescription, failure: true) }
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
                panel.show(request)
                let (batch, status) = try await invoke([request, "--app", app, "--dry-run"])
                if let deadline = session.fallback(request, app: app, status: status, enabled: agent != nil, dry: dry) {
                    guard request == brief(request, lines: 3, characters: 300) else {
                        throw Problem("Too long to confirm. Try a shorter request.")
                    }
                    try confirm("""
                        Not a simple command. Ask the agent?
                        “\(request)”
                        It looks at \(app) and acts there.
                        """, app: app, until: deadline)
                    return
                }
                guard status == 0 else { throw Problem(batch) }
                plan = try Plan(request: request, batch: batch, app: app)
                if dry { finish("Dry run, would:\n\(plan.summary)"); return }
                session.preview(plan)
                if case let .confirming(_, deadline) = session {
                    try confirm(plan.summary, app: app, until: deadline)
                    return
                }
            }
            panel.show("Running: \(plan.request)")
            let (output, status) = try await invoke(plan.arguments, expected: plan.batch)
            guard status == 0 else { throw Problem(output) }
            finish(plan.report(output))
        } catch {
            if !Task.isCancelled { finish(error.localizedDescription, failure: true) }
        }
    }

    private func confirm(_ prompt: String, app: String, until deadline: ContinuousClock.Instant) throws {
        try hotKeys.enableEscape(true)
        panel.show(confirmation(prompt, app: app, chord: chord))
        timer = Task {
            try? await Task.sleep(until: deadline, clock: .continuous)
            if !Task.isCancelled { stop() }
        }
    }

    private func ask(_ request: String, app: String) async {
        guard let agent, !Task.isCancelled else { return }
        panel.show("Asking the agent… Tap \(chord) to stop.")
        do {
            let args = [request, "--app", app] + (agent.model.isEmpty ? [] : ["--model", agent.model])
            let (output, status) = try await invoke(args, streaming: true)
            finish(fromAgent(output), failure: status != 0)
        } catch {
            if !Task.isCancelled { finish(error.localizedDescription, failure: true) }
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
                panel.show("Tap \(chord) to stop.\n" + fromAgent(recent.joined(separator: "\n")))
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
