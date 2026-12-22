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
    private var work, timer: Task<Void, Never>?
    private var process: Process?
    private let ruby, wrangle, chord: String
    private let heard: String?
    private let dry: Bool

    init(_ args: [String]) throws {
        guard args.count >= 6, args[0] == "--ruby", args[2] == "--wrangle", args[4] == "--key" else {
            throw Problem("Start with wrangle voice")
        }
        ruby = args[1]; wrangle = args[3]; chord = args[5]
        var rest = args.dropFirst(6)
        dry = rest.first == "--dry-run"
        if dry { rest.removeFirst() }
        guard rest.isEmpty || (rest.count == 2 && rest.first == "--heard") else { throw Problem("Invalid voice arguments") }
        heard = rest.last
        super.init()
    }

    func run() {
        status.button?.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Wrangle Voice")
        let menu = NSMenu()
        menu.addItem(withTitle: "Hold \(chord)" + (dry ? " (dry run)" : ""), action: nil, keyEquivalent: "")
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
        let missing = [trusted ? nil : "Accessibility", sees ? nil : "Screen Recording"].compactMap { $0 }
        guard !missing.isEmpty else { return }
        finish("Allow Wrangle Voice in System Settings > Privacy & Security: \(missing.joined(separator: ", "))",
               failure: false)
    }

    @objc private func quit() { stop(); NSApp.terminate(nil) }

    @objc private func stop() {
        work?.cancel()
        recording?.cancel()
        mic?.finish()
        if let process, process.isRunning { process.terminate() }
        finish("")
    }

    private func finish(_ message: String, failure: Bool = false) {
        timer?.cancel()
        try? hotKeys.enableEscape(false)
        session.cancel()
        mic = nil; recording = nil
        guard !message.isEmpty else { panel.orderOut(nil); return }
        panel.show(failure ? "Failed: \(message)" : message, failure: failure)
        timer = Task {
            try? await Task.sleep(for: .seconds(failure ? 7 : 4))
            if !Task.isCancelled { panel.orderOut(nil) }
        }
    }

    private func key(_ down: Bool) {
        guard session != .running, process == nil else { return }
        if down {
            timer?.cancel()
            if let confirmed = session.press() {
                try? hotKeys.enableEscape(false)
                work = Task { await submit(confirmed) }
            } else if session == .listening {
                listen()
            } else { stop() }
        } else if session.release() {
            try? hotKeys.enableEscape(false)
            mic?.finish()
            work = Task { await submit(nil) }
        }
    }

    private func listen() {
        do { try hotKeys.enableEscape(true) } catch { finish(error.localizedDescription, failure: true); return }
        panel.show("Listening…")
        guard heard == nil else { return }
        let microphone = Microphone()
        mic = microphone
        recording = Task { [self] in
            do {
                return try await microphone.listen { [weak self] text in
                    guard let self, self.mic === microphone, self.session == .listening else { return }
                    self.panel.show("Listening…\n\(text)")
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
                panel.show(request)
                let batch = try await invoke([request, "--front", "--dry-run"])
                plan = try Plan(request: request, batch: batch)
                if dry { finish("Dry run, would:\n\(plan.summary)"); return }
                session.preview(plan)
                if case let .confirming(_, deadline) = session {
                    try hotKeys.enableEscape(true)
                    panel.show("\(plan.summary)\n\nTap \(chord) again within 8 s to do it, or Esc to cancel.")
                    timer = Task {
                        try? await Task.sleep(until: deadline, clock: .continuous)
                        if !Task.isCancelled { stop() }
                    }
                    return
                }
            }
            panel.show("Running: \(plan.request)")
            let output = try await invoke([plan.request, plan.flag], expected: plan.batch)
            finish(plan.report(output))
        } catch {
            if !Task.isCancelled { finish(error.localizedDescription, failure: true) }
        }
    }

    private func invoke(_ args: [String], expected: String? = nil) async throws -> String {
        let child = Process(), pipe = Pipe()
        child.executableURL = URL(fileURLWithPath: ruby)
        child.arguments = [wrangle, "do"] + args
        var env = ProcessInfo.processInfo.environment
        env["WRANGLE_VOICE_EXPECTED_BATCH"] = expected
        child.environment = env
        child.standardOutput = pipe; child.standardError = pipe
        try child.run()
        process = child
        defer { process = nil }
        let output = await Task.detached {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            child.waitUntilExit()
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
        try Task.checkCancellation()
        // The tool that acts calls its caller a terminal; here the permission belongs to this app.
        let said = output.replacingOccurrences(of: "this terminal", with: "Wrangle Voice")
        guard child.terminationStatus == 0 else { throw Problem(said.isEmpty ? "Exit \(child.terminationStatus)" : said) }
        return output
    }
}
