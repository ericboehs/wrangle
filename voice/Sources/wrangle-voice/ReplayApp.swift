import AppKit
import ApplicationServices
import VoiceCore

/// Reads the host of the page in the front browser window, off the main thread, as `this-mac --front-site` does.
enum FrontSiteRead {
    @MainActor
    static func start() -> Task<String, Never> {
        let front = NSWorkspace.shared.frontmostApplication
        let bundle = front?.bundleIdentifier ?? ""
        let pid = front?.processIdentifier ?? 0
        guard Replay.isBrowser(bundle), pid != 0 else { return Task { "" } }
        return Task.detached(priority: .userInitiated) { host(pid: pid) }
    }

    @MainActor
    static func current() async -> String {
        await start().value
    }

    static func read(bundle: String, pid: pid_t) async -> String {
        guard Replay.isBrowser(bundle), pid != 0 else { return "" }
        return await Task.detached(priority: .userInitiated) { host(pid: pid) }.value
    }

    private nonisolated static func host(pid: pid_t) -> String {
        // The same limit as NameWatch: it holds for the whole app.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.1)
        let app = AXUIElementCreateApplication(pid)
        guard let window = element(attribute(app, kAXFocusedWindowAttribute)) else { return "" }
        let deadline = Date().addingTimeInterval(0.4)
        var queue = [window]
        var next = 0
        var seen = 0
        var address = ""
        // Breadth first, stopping at the first web area: that is the outermost one, never a frame's.
        while next < queue.count, seen < 1500, Date() < deadline {
            let node = queue[next]
            next += 1
            seen += 1
            if role(node) == "AXWebArea" {
                if let url = attribute(node, kAXURLAttribute) as? URL { address = url.absoluteString }
                break
            }
            guard Date() < deadline else { break }
            queue += children(node)
        }
        return host(of: address)
    }

    nonisolated static func host(of address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return "" }
        return host.lowercased()
    }

    private nonisolated static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private nonisolated static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private nonisolated static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private nonisolated static func role(_ element: AXUIElement) -> String? {
        attribute(element, kAXRoleAttribute) as? String
    }
}

extension App {
    // MARK: Kept steps in memory

    func keptSessionStarted() {
        keptGeneration += 1
        let generation = keptGeneration
        kept = nil
        keptNoted = false
        let store = keptStore
        let task = Task.detached(priority: .userInitiated) { () -> Result<Kept, KeptError> in
            do { return .success(try store.load()) } catch let error as KeptError { return .failure(error) }
            catch { return .failure(.changed) }
        }
        keptTask = task
        Task { [weak self] in
            let result = await task.value
            guard let self, generation == self.keptGeneration else { return }
            self.finishKeptLoad(result)
        }
    }

    func keptSessionEnded() {
        keptGeneration += 1
        kept = nil
        keptTask = nil
        keptNoted = false
    }

    private func finishKeptLoad(_ result: Result<Kept, KeptError>) {
        guard kept == nil else { return }
        kept = result
        guard case .failure(let error) = result, session.active, !keptNoted else { return }
        keptNoted = true
        // Once per session, and only as a note: a refused file leaves every other sentence alone.
        if session.phase == .listening { note(error.localizedDescription, as: .failure) }
        else { appNote = error.localizedDescription }
    }

    private func loadKept() async -> Result<Kept, KeptError> {
        if let kept { return kept }
        if let task = keptTask {
            let result = await task.value
            finishKeptLoad(result)
            return kept ?? result
        }
        let store = keptStore
        let result = await Task.detached(priority: .userInitiated) { () -> Result<Kept, KeptError> in
            do { return .success(try store.load()) } catch let error as KeptError { return .failure(error) }
            catch { return .failure(.changed) }
        }.value
        finishKeptLoad(result)
        return kept ?? result
    }

    // MARK: Replay

    /// Saved names and the phrases around them come before the local plan and the agent. False when the request
    /// is none of these, or when a saved button name was not on the page and the sentence goes its usual way.
    func replay(_ request: String, number: Int) async throws -> Bool {
        let loaded = await loadKept()
        switch loaded {
        case .failure(let error):
            let message = error.localizedDescription
            switch Replay.withoutStore(request, error: message) {
            case .usual:
                replayState.requestStarted(savedPhrase: false)
                return false
            case .forgetEverything:
                replayState.requestStarted(savedPhrase: true)
                return askForgetEverything(number: number)
            case .say(let text):
                replayState.requestStarted(savedPhrase: true)
                done(text, as: .failure, number: number)
                return true
            }
        case .success(let kept):
            return try await replay(request, kept: kept, number: number)
        }
    }

    private func replay(_ request: String, kept: Kept, number: Int) async throws -> Bool {
        if let command = Replay.command(request, kept: kept) {
            switch command {
            case let .rememberAs(name):
                return await remember(name: name, number: number)
            case .remember:
                return await remember(name: nil, number: number)
            case .list:
                replayState.requestStarted(savedPhrase: true)
                done(Replay.listText(kept), as: .done, number: number)
            case let .show(name):
                replayState.requestStarted(savedPhrase: true)
                let routine = kept.routine(named: name)
                let buttons = kept.buttons(named: name)
                guard routine != nil || !buttons.isEmpty else {
                    done("There is nothing saved as “\(name)”.", as: .failure, number: number)
                    return true
                }
                var parts = [String]()
                if let routine { parts.append(Replay.showText(routine)) }
                if !buttons.isEmpty { parts.append(Replay.showButtonsText(buttons)) }
                done(parts.joined(separator: "\n"), as: .done, number: number)
            case let .forget(name):
                replayState.requestStarted(savedPhrase: true)
                var copy = kept
                let routine = copy.removeRoutine(named: name)
                let buttons = copy.removeButtons(named: name)
                guard routine || !buttons.isEmpty else {
                    done("There is nothing saved as “\(name)”.", as: .failure, number: number)
                    return true
                }
                do {
                    try keptStore.save(copy)
                    self.kept = .success(copy)
                    done(Replay.forgotText(name: name, routine: routine, buttons: buttons), as: .done, number: number)
                } catch {
                    done(error.localizedDescription, as: .failure, number: number)
                }
            case .forgetEverything:
                replayState.requestStarted(savedPhrase: true)
                return askForgetEverything(number: number)
            }
            return true
        }
        if let routine = kept.routine(named: request) {
            replayState.requestStarted(savedPhrase: false)
            planned.drop()
            startReplay(routine, number: number)
            return true
        }
        if Replay.clickTarget(request) != nil {
            let front = NSWorkspace.shared.frontmostApplication
            let bundle = front?.bundleIdentifier ?? ""
            let candidates = Replay.buttons(for: request, bundle: bundle, in: kept.buttons)
            if !candidates.isEmpty {
                let site = await FrontSiteRead.read(bundle: bundle, pid: front?.processIdentifier ?? 0)
                if let button = Replay.button(for: request, bundle: bundle, site: site, in: candidates),
                   let app = front?.localizedName, !app.isEmpty {
                    replayState.requestStarted(savedPhrase: false)
                    planned.drop()
                    let handled = await runSavedButton(button, request: request, app: app, bundle: bundle, number: number)
                    if handled { return true }
                    return false
                }
            }
        }
        replayState.requestStarted(savedPhrase: false)
        return false
    }

    private func askForgetEverything(number: Int) -> Bool {
        guard session.ask(.forgetEverything) else {
            done("Not now.", as: .failure, number: number)
            return true
        }
        putQuestion(KeptStore.forgetQuestion, detail: "The saved steps move aside to voice-kept.json.old.")
        return true
    }

    func forgetEverythingConfirmed(number: Int) async {
        do {
            let store = keptStore
            _ = try await Task.detached(priority: .userInitiated) { try store.forgetEverything(confirmed: true) }.value
            self.kept = .success(Kept())
            keptTask = nil
            done("Forgot everything saved.", as: .done, number: number)
        } catch {
            done(error.localizedDescription, as: .failure, number: number)
        }
    }

    private func nextCardID() -> Int {
        nextCard += 1
        return nextCard
    }

    private func remember(name: String?, number: Int) async -> Bool {
        replayState.requestStarted(savedPhrase: true)
        if let name {
            if let problem = Replay.nameProblem(name) {
                done(problem, as: .failure, number: number)
                return true
            }
            return await rememberRoutine(name: name, number: number)
        }
        if let button = replayState.buttonCandidate {
            return askCard(Replay.makeButtonCard(button, id: nextCardID()), number: number)
        }
        if let repaired = replayState.repairedName, replayState.that != nil {
            return await rememberRoutine(name: repaired, number: number)
        }
        done("Say “remember that as” and a name.", as: .failure, number: number)
        return true
    }

    private func rememberRoutine(name: String, number: Int) async -> Bool {
        guard let last = replayState.that else {
            done("There is nothing finished to remember yet.", as: .failure, number: number)
            return true
        }
        do {
            let result = try await replayCheck(name: name, request: last.request, ran: last.ran, end: last.end)
            return askCard(Replay.makeCard(result, id: nextCardID()), number: number)
        } catch {
            done(error.localizedDescription, as: .failure, number: number)
            return true
        }
    }

    private func askCard(_ result: Result<ReplayCard, ReplayFailure>, number: Int) -> Bool {
        switch result {
        case let .failure(error):
            done(error.localizedDescription, as: .failure, number: number)
        case let .success(card):
            guard session.ask(.save(card)) else {
                done("Not now.", as: .failure, number: number)
                return true
            }
            putQuestion(card.words, detail: card.more)
        }
        return true
    }

    func save(_ card: ReplayCard, number: Int) async {
        do {
            let store = keptStore
            let saved = try await Task.detached(priority: .userInitiated) { () -> Kept in
                var loaded = try store.load()
                switch card.kind {
                case let .routine(routine, _, _):
                    try loaded.put(routine)
                case let .button(button):
                    try loaded.put(button)
                }
                try store.save(loaded)
                return loaded
            }.value
            self.kept = .success(saved)
            replayState.saved()
            switch card.kind {
            case let .routine(routine, _, _):
                done("Saved “\(routine.name)”.", as: .done, number: number)
            case let .button(button):
                done("Saved “\(button.words)”.", as: .done, number: number)
            }
        } catch {
            done(error.localizedDescription, as: .failure, number: number)
        }
    }

    private func startReplay(_ routine: ReplayRoutine, number: Int) {
        guard !dry else {
            done("Dry run, would replay “\(routine.name)”.", as: .done, number: number)
            return
        }
        let front = NSWorkspace.shared.frontmostApplication
        guard let app = front?.localizedName, !app.isEmpty else {
            done("Cannot tell which app is in front.", as: .failure, number: number)
            return
        }
        guard session.delegate() else { return }
        steps = []
        panel.show(.agent, "Replay “\(routine.name)”…")
        do {
            try sendReplay(routine, app: app, number: number)
            apply(session.agentStarted())
        } catch {
            done(error.localizedDescription, as: .failure, number: number)
        }
    }

    private func sendReplay(_ routine: ReplayRoutine, app: String, number: Int) throws {
        if agentProcess?.isRunning != true { try launchAgent(agent ?? "") }
        agentRequest = Request(number: number, text: routine.request, app: app, replayName: routine.name)
        tell(.replay(number, name: routine.name, app: app, routine: routine, agent: agent != nil))
    }

    private func runSavedButton(_ button: ButtonName, request: String, app: String, bundle: String, number: Int) async -> Bool {
        do {
            let plan = try Replay.buttonPlan(button, app: app, said: request)
            let result = await runOrAsk(plan, number: number, fallbackOnNotFound: true)
            return result != .notFound
        } catch {
            return false
        }
    }

    private func replayCheck(name: String, request: String, ran: RawJSON, end: RawJSON) async throws -> ReplayCheck {
        let object: [String: Any] = ["name": name, "request": request, "ran": ran.any, "end": end.any]
        let input = try JSONSerialization.data(withJSONObject: object)
        let (output, status) = try await runSealed(["replay-check"], input: input)
        if status != 0, output.isEmpty { throw ReplayFailure("replay-check exited with \(status).") }
        switch Replay.parseCheck(output) {
        case let .success(result): return result
        case let .failure(failure): throw failure
        }
    }

    func runSealed(_ args: [String], input: Data? = nil) async throws -> (String, Int32) {
        let child = try await runner.ready(args)
        let output = Pipe(), stdin = Pipe()
        child.standardOutput = output
        child.standardError = output
        child.standardInput = input == nil ? FileHandle.nullDevice : stdin
        try child.run()
        if let input {
            stdin.fileHandleForWriting.write(input)
            try? stdin.fileHandleForWriting.close()
        }
        defer { if child.isRunning { Self.end(child) } }
        let data = await withTaskCancellationHandler {
            await Task.detached { output.fileHandleForReading.readDataToEndOfFile() }.value
        } onCancel: {
            Task { @MainActor in Self.end(child) }
        }
        await Task.detached { child.waitUntilExit() }.value
        try Task.checkCancellation()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (text, child.terminationStatus)
    }
}
