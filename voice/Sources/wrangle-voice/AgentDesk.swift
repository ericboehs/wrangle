import AVFoundation
import AppKit
import VoiceCore

/// “Ask Builder what broke the build”: one confirmed question to a named agent session, sent in the background so
/// the app stays free for other requests, with the answer shown and its first sentence or two read aloud. The
/// answer is untrusted: it is only shown (marked as the agent's) and spoken.
@MainActor
final class AgentDesk: NSObject, AVSpeechSynthesizerDelegate {
    /// The live session names, the recognizer's vocabulary listens for them.
    static private(set) var names = [String]()

    private let ruby, wrangle, chord: String
    private let dry: Bool
    private let options: Agents.Options
    private var confirm = Agents.Confirm()
    private var waiting = [Int: Task<Void, Never>]()
    /// Answers waiting for the app to be quiet: never shown or spoken over anything else, and never dropped.
    private var inbox = Agents.Inbox<Agents.Answer>()
    private var delivering: Task<Void, Never>?
    /// The last answer stays up this long (or until Esc) before the next replaces it.
    private var answerUntil = ContinuousClock.now
    private var asked = 0
    /// The waiting note is on the panel (Esc only hides it; the answer still comes).
    private var noting = false
    private let voice = AVSpeechSynthesizer()
    /// Esc is taken from every app while it is held, so only as long as something here answers it.
    private var holdEscape = ContinuousClock.now

    /// The panel through the app, so its own hide timer stays in charge. nil seconds: until replaced.
    var present: (Panel.Style, String, String, String, Duration?) -> Void = { _, _, _, _, _ in }
    var dismiss: () -> Void = {}
    /// The app's side of quiet: its session, and whether a command or agent run is going.
    var state: () -> (session: Session, running: Bool) = { (.idle, false) }
    var escapeKey: (Bool) -> Void = { _ in }

    init(ruby: String, wrangle: String, chord: String, dry: Bool, options: Agents.Options) {
        self.ruby = ruby; self.wrangle = wrangle; self.chord = chord; self.dry = dry; self.options = options
        super.init()
        voice.delegate = self
    }

    /// Learns the session names for the recognizer, quietly.
    func warm() {
        guard options.enabled else { return }
        Task {
            if let (out, _) = try? await run(["agents", "parse", "which agents are running"]),
               let names = Agents.Plan.names(out) { Self.names = names }
        }
    }

    /// True when the request was for the agents and has been dealt with (or is waiting on a tap).
    func take(_ request: String) async throws -> Bool {
        guard options.enabled, Agents.might(request) else { return false }
        let (out, _) = try await run(["agents", "parse", request])
        try Task.checkCancellation()
        if let names = Agents.Plan.names(out) { Self.names = names }
        switch Agents.Plan(out) {
        case .none: return false
        case let .list(heading, text): present(.done, heading, text, "", .seconds(10))
        case let .say(heading, text): present(.failure, heading, text, "", .seconds(9))
        case let .ask(question):
            if let problem = question.problem {
                present(.failure, problem, "Nothing was sent.", "", .seconds(9)); return true
            }
            let (heading, detail) = question.prompt
            if dry { present(.done, "Dry run, would " + heading.prefix(1).lowercased() + heading.dropFirst(), "", "", .seconds(7)); return true }
            confirm.offer(question)
            show(.ask, heading, detail, "Tap \(keys(chord)) to send  ·  esc to cancel", for: Agents.Confirm.wait)
            // Unanswered in time: dropped, so queued answers can show and Esc is let go.
            Task {
                try? await Task.sleep(for: Agents.Confirm.wait)
                if confirm.pending == question, confirm.expire() { dismiss() }
                letEscapeGo()
            }
        }
        return true
    }

    /// A question waits for a tap, the speech model's news must not cover it.
    var asking: Bool { confirm.pending != nil }

    /// The talk key went down while the app was idle. True when it was on this question: nothing is sent yet.
    func press() -> Bool {
        switch confirm.press() {
        case .none: return false
        case .early, .down: return true
        }
    }

    /// The key came up. True when it was this question's: a short tap sends, a longer one drops it.
    func release() -> Bool {
        switch confirm.release() {
        case .none: return false
        case let .send(question): send(question); return true
        case .dropped: dismiss(); letEscapeGo(); return true
        }
    }

    /// Still held after a tap's time: the question is dropped and the app listens again. True when it was.
    func hold() -> Bool {
        confirm.hold()
    }

    /// Any key down, or the microphone opening: the voice stops so it never reaches the microphone.
    func hush() {
        voice.stopSpeaking(at: .immediate)
    }

    /// Esc while the app is idle: drops the question, stops the voice, or hides the waiting note.
    func escape() -> Bool {
        let mine = confirm.cancel() || voice.isSpeaking || noting
        voice.stopSpeaking(at: .immediate)
        noting = false
        answerUntil = .now
        if mine { dismiss() }
        return mine
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.letEscapeGo() }
    }

    /// Takes Esc for `seconds`, and the panel with it.
    private func show(_ style: Panel.Style, _ heading: String, _ detail: String, _ hint: String, for seconds: Duration) {
        present(style, heading, detail, hint, seconds)
        holdEscape = .now + seconds
        escapeKey(true)
        Task {
            try? await Task.sleep(for: seconds)
            letEscapeGo()
        }
    }

    /// Lets Esc go once nothing here is left to answer it.
    private func letEscapeGo() {
        guard ContinuousClock.now >= holdEscape, confirm.pending == nil, !voice.isSpeaking, state().session == .idle
        else { return }
        noting = false
        escapeKey(false)
    }

    /// The menu's Stop: stop waiting for every answer too.
    func stop() {
        confirm.cancel()
        voice.stopSpeaking(at: .immediate)
        waiting.values.forEach { $0.cancel() }
        waiting = [:]
        noting = false
    }

    private func send(_ question: Agents.Question) {
        asked += 1
        let id = asked
        noting = true
        show(.working, "Waiting for \(question.name)…", "“\(Agents.visible(question.words))”",
             "esc to hide  ·  the answer shows here when it comes", for: .seconds(8))
        waiting[id] = Task {
            defer { waiting[id] = nil }
            let answer: Agents.Answer
            do {
                let (out, status) = try await run(question.arguments)
                answer = Agents.Answer(out, status: status, name: question.name)
            } catch {
                guard !Task.isCancelled else { return }
                answer = Agents.Answer(error.localizedDescription, status: 1, name: question.name)
            }
            guard !Task.isCancelled else { return }
            inbox.add(answer)
            deliver()
        }
    }

    /// Nothing else is going on: only then may an answer take the panel and the voice.
    private var quiet: Bool {
        let (session, running) = state()
        return Agents.quiet(session, running: running, asking: confirm.pending != nil, speaking: voice.isSpeaking)
            && ContinuousClock.now >= answerUntil
    }

    /// Shows the queued answers one at a time, each only once the app is quiet. However long that takes.
    private func deliver() {
        guard delivering == nil else { return }
        delivering = Task {
            while !inbox.isEmpty {
                if let answer = inbox.next(quiet: quiet) { reveal(answer) } else {
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
            delivering = nil
        }
    }

    /// Called only when quiet, in the same turn as the check, so nothing can come between.
    private func reveal(_ answer: Agents.Answer) {
        noting = false
        let seconds: Duration = answer.replied ? .seconds(20) : .seconds(9)
        show(answer.replied ? .agent : .failure, answer.heading, answer.detail, "esc to dismiss", for: seconds)
        answerUntil = .now + seconds
        if options.speak, !answer.spoken.isEmpty {
            voice.stopSpeaking(at: .immediate)
            voice.speak(AVSpeechUtterance(string: answer.spoken))
        }
    }

    /// `wrangle agents …`, never through a shell. Its output is read whole; stderr is kept apart.
    private func run(_ args: [String]) async throws -> (String, Int32) {
        let child = Process(), pipe = Pipe()
        child.executableURL = URL(fileURLWithPath: ruby)
        child.arguments = [wrangle] + args
        child.environment = options.environment(ProcessInfo.processInfo.environment)
        child.standardOutput = pipe
        child.standardError = FileHandle.nullDevice
        child.standardInput = FileHandle.nullDevice
        try child.run()
        return try await withTaskCancellationHandler {
            let data = await Task.detached { pipe.fileHandleForReading.readDataToEndOfFile() }.value
            await Task.detached { child.waitUntilExit() }.value
            try Task.checkCancellation()
            return (String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
                    child.terminationStatus)
        } onCancel: {
            if child.isRunning { child.terminate() }
        }
    }
}
