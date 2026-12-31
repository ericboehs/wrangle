import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
import VNCCore

/// A risky label the agent's run met before sending anything of the step: `wrangle agent` may put it to the user.
/// Exits with 4, which nothing else uses.
struct AskFirst: Error {
    let message: String
    /// Every reason found before anything of the step was sent, on one line, so a yes covers them all at once.
    init(_ reasons: [String]) { message = FocusGuard.askLine(reasons) }
    init(_ reason: String) { self.init([reason]) }
}

/// `--check-only`: what the step's checks found. Thrown in place of sending the step, so nothing ever follows it.
private struct CheckedOnly: Error {
    let reasons: [String]
}

/// `wrangle do --here`: plain requests carried out on this Mac instead of over VNC. Keys go to the app in
/// front, so it stops as soon as that is not the app it was working in.
@MainActor
enum ThisMac {
    static let usage = "usage: this-mac --batch JSON [--app NAME | --front] [--shot OUT.png|jpg] or this-mac (--app NAME | --front) --shot OUT.png|jpg"
    private static var pinned = false
    /// The agent's runs: only they pass --refuse-text. Plain voice and `wrangle do` requests stay as they were.
    static var strict: Bool { refused != nil }
    /// With --refuse-text: no click lands on a line of the screen that matches.
    private static var refused: NSRegularExpression?
    static var rowRisk: NSRegularExpression? {
        pinned && !checkOnly && !preparing && !afterRightClick && allowedAsks.isEmpty ? refused : nil
    }
    /// With --allow-ask: the reasons the user said yes to for this one step. Only an AskFirst whose reason is
    /// exactly one of them goes on; the never-allowed refusals cannot be waived.
    static var allowedAsks: [String] = []
    /// With --check-only: the one step's checks run and report every reason to ask, and no input is ever sent.
    static var checkOnly = false
    private static var preparing = false
    private static var localQuestion = false
    private static var verifyPrepared: ((Bool) throws -> Void)?
    private static var preparedStrip: (Framebuffer) -> Bool = { _ in false }
    /// With --after-right-click: the agent's last click was one, so this one may pick in a menu the page draws.
    private static var afterRightClick = false
    /// With --said: the user's own words hold the name the agent clicks, so it may be a press.
    static var said = false
    static var clearText = false
    static var recoveryToken: String?
    static var recoveryWords: String?
    private static var recoveryClick: String?
    private static var requiredInput: String?
    /// With --misheard: all that Wrangle Voice heard, for a click whose verb came out as another word.
    static var misheard: MisheardClick?
    /// With --require-site: the host the front page must still have right before the press or key.
    private static var requireSite: String?
    /// With --tell-site: print the host as the first line, before anything from the page.
    private static var tellSite = false
    private static var siteTold = false
    private static var lastSiteCheck = Date.distantPast
    /// Whether input was already sent in this step.
    private static var inputSent = false
    /// The whole request is one plain click by its words.
    private static var onlyClick = false
    private static var onScreen: [OCRLine] = []
    static var expected: pid_t = 0
    /// Where the last picture came from: pixels per point, and the display's top-left corner in points.
    static var scale = 2.0
    static var origin = CGPoint.zero
    private static var displaySize = CGSize.zero
    /// Kept here because the capture configuration does not hold on to its colour.
    private static let grey = CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1)

    static func run(_ arguments: [String]) async throws -> Int32 {
        if arguments.first == "--recovery-target" {
            expected = frontmost()
            limitAccessibility()
            let words = arguments.dropFirst().joined(separator: " ")
            if let selection = recoveryTarget(words: words.isEmpty ? nil : words) { print(selection) }
            return 0
        }
        if arguments == ["--terminal-input"] {
            expected = frontmost()
            let data = try JSONSerialization.data(withJSONObject: terminalInput(expected))
            print(String(decoding: data, as: UTF8.self))
            return 0
        }
        if arguments == ["--watch-front"] {
            expected = frontmost()
            return YouTube.singlePlayer(named: false) == nil ? LocalBatch.unavailable : 0
        }
        // For the agent's guard: the name of the app in front, as every check here spells it. Needs no permission.
        if arguments == ["--front-name"] {
            let pid = frontmost()
            guard pid != 0 else { throw VNCTransportError("no front app") }
            let app = AXUIElementCreateApplication(pid)
            let window = element(attribute(app, kAXFocusedWindowAttribute))
            let focused = element(attribute(app, kAXFocusedUIElementAttribute))
            print(frontDescription(
                name: name(of: pid), bundle: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                window: window.flatMap { attribute($0, kAXTitleAttribute) as? String } ?? "",
                role: focused.flatMap(role) ?? "",
                identifier: focused.flatMap { attribute($0, kAXIdentifierAttribute) as? String } ?? ""))
            return 0
        }
        // The host of the page in the front browser window: only the host, never the path, query or title.
        if arguments == ["--front-site"] {
            let pid = frontmost()
            guard pid != 0 else { throw VNCTransportError("no front app") }
            print(readFrontSite(pid: pid))
            return 0
        }
        // For the agent's pin: the app an opened address lands in.
        if arguments == ["--browser-name"] {
            guard let url = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.invalid")!)
            else { throw VNCTransportError("cannot identify the default browser") }
            print(frontDescription(name: url.deletingPathExtension().lastPathComponent,
                                   bundle: Bundle(url: url)?.bundleIdentifier))
            return 0
        }
        if arguments == ["--keep-pointer"] { return PointerKeeper.run(pointer) }
        letGoOnTerm()
        // However it ends. A click's own check and the picture have been made by then.
        defer {
            mouse.end()
            // A refusal may come before macOS is done with the warm-up, which can take most of a second.
            if onlyClick { ScreenPicture.finish(within: 2) }
        }
        var args = arguments
        var app: String?
        var batch: String?
        var shot: String?
        var front = false
        var locate: String?
        var heard: String?
        var destinations: Destinations?
        while let first = args.first {
            args.removeFirst()
            let (flag, inline) = WrangleVNC.splitOption(first)
            if let inline { args.insert(inline, at: 0) }
            if flag == "--front" { front = true; continue }
            if flag == "--require-front" { pinned = true; continue }
            if flag == "--check-only" { checkOnly = true; continue }
            if flag == "--prepare-click" { preparing = true; continue }
            if flag == "--prepare-local" { preparing = true; localQuestion = true; continue }
            if flag == "--after-right-click" { afterRightClick = true; continue }
            if flag == "--said" { said = true; continue }
            if flag == "--clear-text" { clearText = true; continue }
            if flag == "--by-sound" { NamedElements.bySound = true; continue }
            if flag == "--no-groups" { NamedElements.groups = false; continue }
            if flag == "--tell-site" { tellSite = true; continue }
            if flag == "--recoverable" {
                guard !args.isEmpty else { throw VNCUsageError(usage) }
                recoveryToken = args.removeFirst()
                continue
            }
            if flag == "--recovery-words" {
                guard !args.isEmpty else { throw VNCUsageError(usage) }
                recoveryWords = args.removeFirst()
                continue
            }
            if flag == "--require-input" {
                guard !args.isEmpty else { throw VNCUsageError(usage) }
                requiredInput = args.removeFirst()
                continue
            }
            if flag == "--require-site" {
                guard !args.isEmpty else { throw VNCUsageError(usage) }
                requireSite = args.removeFirst()
                continue
            }
            guard ["--app", "--batch", "--shot", "--refuse-text", "--allow-ask", "--locate", "--owners", "--misheard", "--destinations"].contains(flag), !args.isEmpty else {
                throw VNCUsageError(usage)
            }
            let value = args.removeFirst()
            switch flag {
            case "--refuse-text": refused = try NSRegularExpression(pattern: value)
            case "--allow-ask": allowedAsks.append(value)
            case "--owners": SystemDialogs.owners = try JSONDecoder().decode(SystemDialog.Owners.self, from: Data(value.utf8))
            case "--app": app = value
            case "--batch": batch = value
            case "--locate": locate = value
            case "--misheard": heard = value
            case "--destinations": destinations = try JSONDecoder().decode(Destinations.self, from: Data(value.utf8))
            default: shot = value
            }
        }
        guard app == nil || !front, !pinned || app != nil, allowedAsks.isEmpty || pinned else {
            throw VNCUsageError(usage)
        }
        if let locate {
            guard batch == nil, shot == nil, let app, pinned, let queries = DrawLocate.queries(locate) else {
                throw VNCUsageError("usage: this-mac --app NAME --require-front --locate JSON")
            }
            return try await find(queries, in: app)
        }
        guard let batch else {
            guard let shot, app != nil || front else { throw VNCUsageError(usage) }
            try checkAllowed(looks: true)
            // Looking must never launch or activate an app.
            expected = frontmost()
            if let app, name(of: expected).caseInsensitiveCompare(app) != .orderedSame {
                guard !pinned, let running = try find(app, among: NSWorkspace.shared.runningApplications) else {
                    throw VNCTransportError("\(app) is not in front")
                }
                expected = running.processIdentifier
            }
            guard expected != 0 else { throw VNCTransportError("no front app") }
            try await save(to: shot)
            return 0
        }
        var parts = try LocalBatch.parse(batch, guarded: strict)
        let choosing = if case .choose = parts[0] { true } else { false }
        if checkOnly {
            // Only an agent run's one step, in the app already in front: nothing to open, hide, scroll or save.
            let steps: Int? = parts.count == 1 ? { if case .steps(let steps, _) = parts[0] { steps.count } else { nil } }() : nil
            guard FocusGuard.checkOnlyUsable(strict: strict, pinned: pinned, app: app != nil, waivers: allowedAsks.count,
                                             shot: shot != nil, steps: choosing ? 1 : steps)
            else { throw VNCUsageError("--check-only takes one step, --app NAME --require-front --refuse-text, and nothing else") }
        }
        guard !NamedElements.bySound || (!strict && allowedAsks.isEmpty && LocalBatch.mayGoBySound(parts)) else {
            throw VNCUsageError("--by-sound takes one plain click by its words, or one app to open, place or hide, and nothing else")
        }
        let lone = LocalBatch.loneClick(parts)
        onlyClick = lone != nil
        if preparing {
            guard !checkOnly, pinned, strict != localQuestion, onlyClick, !afterRightClick, allowedAsks.isEmpty,
                  !NamedElements.bySound, heard == nil, !carefulClicks,
                  Playback.frontClick(lone) == nil else { throw VNCUsageError(usage) }
            checkOnly = true
        }
        guard !said || (strict && pinned && lone != nil && allowedAsks.isEmpty && !checkOnly && !afterRightClick) else {
            throw VNCUsageError("--said takes one plain click of the agent's by its words, and nothing else")
        }
        if let heard {
            guard !strict, pinned, allowedAsks.isEmpty, !NamedElements.bySound, shot == nil, let lone
            else { throw VNCUsageError("--misheard takes one plain click by its words, and nothing else") }
            // Another verb is no mistake: the request goes on as it was heard.
            guard let click = MisheardClick(heard, clicks: lone) else { return LocalBatch.unfound }
            misheard = click
        }
        if NamedElements.bySound, let destinations, let name = LocalBatch.appToFind(parts[0]),
            let match = try heardApp(name, part: parts[0], placing: parts.count == 2, destinations: destinations) {
            if case .hideApp = parts[0] { parts[0] = .hideApp(match.name) }
            else if let url = destinations.site(match) { parts[0] = .openURL(url) }
            else { parts[0] = .openApp(match.name) }
        }
        if case .address = parts[0], !(front || pinned) {
            throw VNCUsageError("the address bar needs --front or --app NAME --require-front")
        }
        switch parts[0] {
        case .steps, .wheel, .select, .place, .playback, .seek, .seekTo, .videoSound, .choose:
            guard app != nil || front else {
                throw VNCUsageError("say which app: --app NAME, or --front for the one in front")
            }
        default: break
        }
        // Everything that can be wrong is found before anything is opened or sent.
        for case .openURL(_, let browser?) in parts {
            guard Browsers.isKnown(Bundle(path: try path(of: browser))?.bundleIdentifier) else {
                throw VNCUsageError("\(browser) is not a browser")
            }
        }
        let layout = !strict && (parts.count == 2 || parts.count == 4) && parts.enumerated().allSatisfy { index, part in
            if index.isMultiple(of: 2), case .openApp = part { return true }
            if !index.isMultiple(of: 2), case .place = part { return true }
            return false
        }
        let targeted = parts.count == 2 && {
            guard case .openApp = parts[0] else { return false }
            switch parts[1] {
            case .wheel: return true
            case .steps(let steps, _):
                if steps.count == 1, case .key = steps[0].action { return true }
                return false
            default: return false
            }
        }()
        for name in parts.compactMap(LocalBatch.appToOpen) {
            let bundle = URL(fileURLWithPath: try path(of: name)).resolvingSymlinksInPath()
            let fileName = bundle.deletingPathExtension().lastPathComponent
            // The agent's guard judged the name asked for, so it must ask again with the app's own.
            if aliasRefused(asked: name, fileName: fileName, strict: strict || targeted) {
                throw VNCUsageError("use the app's full name, \(fileName), not \"\(name)\"")
            }
        }
        if let app, !pinned { _ = try path(of: app) }
        for case .hideApp(let name) in parts { _ = try running(named: name) }
        for case .steps(let steps, _) in parts {
            for case .key(let combo, let keysyms) in steps.map(\.action) { _ = try key(for: keysyms, combo: combo) }
        }
        try checkAllowed(looks: shot != nil || parts.contains(where: looks))
        // Voice has already completed the first opening. Its entire preview was checked
        // before dispatch; pin the rest to that same running process, even after a yes.
        let resumed = ProcessInfo.processInfo.environment["WRANGLE_VOICE_OPENED_PID"].flatMap(Int32.init)
        if let resumed, pinned, !strict {
            guard resumed > 0, frontmost() == resumed else { throw VNCTransportError("The opened app is no longer in front") }
            switch parts.first {
            case .openApp, .openURL: break
            default: throw VNCUsageError("Expected an opening step")
            }
            // An early app opening may already have a visible window. A single scroll
            // needs no launch delay then; keep the usual wait for URLs and new windows.
            if parts.count == 2, case .openApp = parts[0], case .wheel = parts[1], hasWindow(resumed) {
                expected = resumed
                try checkFront()
            } else {
                try await settle(on: resumed, named: name(of: resumed))
                expected = resumed
            }
        } else if let app, pinned || choosing {
            expected = frontmost()
            guard expected != 0, name(of: expected).caseInsensitiveCompare(app) == .orderedSame else {
                throw VNCTransportError("\(app) is no longer in front")
            }
        } else if let app, parts.first != .openApp(app) { parts.insert(.openApp(app), at: 0) }
        // Not for a click that is refused already.
        if onlyClick {
            ScreenPicture.warm()
            // Load Vision beside capture startup, including the read-only pass before asking.
            if strict { Task.detached { _ = try? await WrangleVNC.recognizeText(Framebuffer(width: 240, height: 80)) } }
        }

        tellSiteAtStart()
        let singlePlacement = !strict && ((layout && parts.count == 2) || (parts.count == 1 && {
            if case .place = parts[0] { return true }
            return false
        }()))
        var undo = (singlePlacement ? WindowUndo.recentPlacement() : nil) ?? windowUndo(layout ? frontmost() : expected)
        // A continuing placement replaces the previous record atomically after moving.
        if !checkOnly, parts.first != .undoPlacement, undo.moves.isEmpty { try WindowUndo.clear() }
        var playerClick = false
        for (index, part) in parts.enumerated() {
            if index == 0, resumed != nil, pinned, !strict { print("open ok"); continue }
            opening = index == 0
            inputSent = false
            if pinned { try checkFront() }
            switch part {
            case .settings(let page):
                guard let url = page.installedURL, NSWorkspace.shared.open(url) else {
                    throw VNCTransportError("That System Settings page is not installed or could not be opened")
                }
                print("settings \(page.rawValue) ok")
            case .undoPlacement:
                try await putBack(WindowUndo.take())
            case .address(let text, let enter):
                if expected == 0 { expected = frontmost() }
                try await address(text, enter: enter)
                print("address ok")
            case .openApp(let name):
                let lastLocal = !strict && shot == nil && index == parts.count - 1
                try await open(app: name, announced: name != app, targeted: targeted || layout, lastLocal: lastLocal)
            case .openURL(let url, let browser):
                let sure = try await open(url: url, in: browser)
                if let soundedApp { sayHeard("opened", soundedApp.app.name) }
                if !sure, index + 1 < parts.count {
                    WrangleVNC.output.err("the steps after opening the address were not done: another app may still come to the front")
                    if let shot { try await save(to: shot) }
                    return 1
                }
            case .hideApp(let name): try await hide(app: name)
            case .choose(let choice):
                if expected == 0 { expected = frontmost() }
                let result = try choose(choice)
                if result != 0 || checkOnly { return result }
            case .videoSound(let sound, let named):
                if expected == 0 { expected = frontmost() }
                let status = try await YouTube.sound(sound, named: named)
                if status != 0 { return status }
            case .seekTo(let at, let play, let named):
                if expected == 0 { expected = frontmost() }
                let status = try await YouTube.seek(at, named: named, absolute: true, play: play)
                if status != 0 { return status }
            case .seek(let seconds, let named):
                if expected == 0 { expected = frontmost() }
                let status = try await YouTube.seek(seconds, named: named)
                if status != 0 { return status == LocalBatch.unfound && index > 0 ? 1 : status }
            case .playback(let action, let target):
                if expected == 0 { expected = frontmost() }
                try checkSiteBeforeInput()
                switch try await Players.perform(action, target: target) {
                case .done: observedStep = action.rawValue
                case .explain(let message):
                    WrangleVNC.output.err(message)
                    return LocalBatch.unavailable
                case .nothingPressed:
                    WrangleVNC.output.err("No single player to \(action.rawValue); nothing pressed")
                    return index == 0 ? LocalBatch.unfound : 1
                case .unconfirmed:
                    WrangleVNC.output.err("Sent \(action.rawValue), but the player did not confirm it. Do not try again.")
                    return LocalBatch.unconfirmed
                }
            case .place(let to, _):
                if expected == 0 { expected = frontmost() }
                if undo.front == 0 { undo = windowUndo(expected) }
                let continuing = singlePlacement && !undo.moves.isEmpty
                try await place(to, undo: &undo, remember: !strict && (layout || parts.count == 1))
                // A successful restore or unidentifiable window left no new undo record.
                if continuing, undo.moves.count == 1 { try WindowUndo.clear() }
            case .wheel, .steps, .select:
                if expected == 0 { expected = frontmost() }
                if let lone, let target = ProcessInfo.processInfo.environment["WRANGLE_VOICE_WINDOW"] {
                    try verifyWindow(target, query: lone)
                }
                if !checkOnly, !afterRightClick, misheard == nil, allowedAsks.isEmpty,
                    let action = Playback.frontClick(lone),
                    Browsers.isKnown(NSRunningApplication(processIdentifier: expected)?.bundleIdentifier) {
                    try checkSiteBeforeInput()
                    switch try await Players.perform(action, target: .youtube, focusedClick: true) {
                    case .nothingPressed: break // Ordinary named click, including on non-watch pages.
                    case .done:
                        playerClick = true
                        continue
                    case .explain(let message):
                        WrangleVNC.output.err(message)
                        return LocalBatch.unavailable
                    case .unconfirmed:
                        WrangleVNC.output.err("YouTube did not confirm \(action.rawValue). Do not try again.")
                        return LocalBatch.unconfirmed
                    }
                }
                if try await run(part, before: Array(parts[(index + 1)...])) == false {
                    if let shot {
                        do { try await save(to: shot) } catch { WrangleVNC.output.err("no picture: \(error)") }
                    }
                    if unfound, absentInFront, pinned, !strict, !preparing, !checkOnly, !afterRightClick,
                       shot == nil, misheard == nil, allowedAsks.isEmpty, let lone, let allowed = otherApps,
                       SystemDialogs.shown == nil, menuWindows().isEmpty, NamedElements.near.isEmpty,
                       try await bringForward(lone, allowed: allowed, sound: NamedElements.bySound) { return 9 }
                    return index == 0 && unfound ? LocalBatch.unfound : 1
                }
            }
        }
        if let shot {
            if pinned, parts.count == 1 {
                if singleClickEffect == true { WrangleVNC.output.err("Observed click effect") }
                else if let observedStep { WrangleVNC.output.err("Observed step: \(observedStep)") }
            }
            try await pause(ClickEffect.resultDelay(effect: pinned && parts.count == 1 ? singleClickEffect : nil))
            do { try await save(to: shot) } catch {
                // The press is done and seen: a failure here would read as if it were not.
                switch parts.last {
                case .playback, .seek, .seekTo, .videoSound, .choose: break
                default: if !playerClick { throw error }
                }
                WrangleVNC.output.err("no picture: \(error)")
            }
        }
        return 0
    }

    private static func looks(_ part: LocalPart) -> Bool {
        guard case .steps(let steps, _) = part else { return false }
        return steps.contains { step in
            if case .click = step.action { return true }
            return step.expect != nil
        }
    }

    private static func checkAllowed(looks: Bool) throws {
        try checkUnlocked()
        guard CGPreflightPostEventAccess() else {
            throw VNCTransportError(mayNotControl)
        }
        guard !looks || CGPreflightScreenCaptureAccess() else {
            throw VNCTransportError(
                "this terminal may not see the screen, which a click by its text needs: allow it in System Settings > Privacy & Security > Screen & System Audio Recording")
        }
    }

    private static func checkUnlocked() throws {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        if session?["CGSSessionScreenIsLocked"] as? Bool == true { throw VNCTransportError("the screen is locked") }
    }

    // MARK: Apps

    /// No app has the name. Found out before anything is opened or sent.
    struct NoApp: Error, CustomStringConvertible { let description: String }

    private static func path(of name: String) throws -> String {
        if let soundedApp, soundedApp.app.name == name { return soundedApp.app.path }
        guard let path = try installedLookup(name).path else { throw NoApp(description: AppNames.missing(name)) }
        return path
    }

    /// The app that opens or hides in place of the name heard, which no app has.
    private static var soundedApp: (heard: String, app: NamedApp)?

    private static func identity(_ app: NamedApp) -> String { Bundle(path: app.path)?.bundleIdentifier ?? app.path }

    /// With --by-sound: nil when an app has the name, else the one that sounds like it. Throws when that is not clear.
    private static func heardApp(_ name: String, part: LocalPart, placing: Bool, destinations: Destinations) throws -> NamedApp? {
        let hiding: [NSRunningApplication]?
        if case .hideApp = part {
            let running = regular()
            if try find(name, among: running) != nil { return nil }
            hiding = running
        } else { hiding = nil }
        let lookup = try installedLookup(name)
        guard lookup.path == nil else { return nil }
        let sites = if case .openApp = part, !placing { destinations.names } else { [NamedApp]() }
        if let exact = sites.first(where: { $0.name.lowercased() == name.lowercased() }) { return exact }
        let there = (hiding ?? regular()).compactMap { app in
            app.bundleURL.map { NamedApp(name: app.localizedName ?? "", path: $0.path) }
        }
        let disk = lookup.apps
        let apps = there + disk
        let spokenOpen = if case .openApp = part { destinations.spokenOpen == true } else { false }
        let result = placing ? AppNames.forPlacement(name, running: there, installed: disk, identity: identity)
            : AppNames.bySound(name, in: apps + sites, spokenOpen: spokenOpen, identity: identity)
        switch result {
        case .clear(let app):
            guard destinations.site(app) != nil || destinations.permits(app, aliases: apps, bundle: identity(app)) else {
                throw VNCUsageError("That app cannot be opened or hidden by sound. Say its exact name.")
            }
            soundedApp = (FocusGuard.quoteLine(name), app)
            return app
        case .near(let names):
            let missing = AppNames.missing(name, near: names)
            if placing, !names.isEmpty { throw VNCUsageError(missing) }
            if case .hideApp = part { throw VNCUsageError(missing) }
            throw NoApp(description: missing)
        }
    }

    private static func installedLookup(_ name: String) throws -> (path: String?, apps: [NamedApp]) {
        try AppNames.lookup(name, exact: NSWorkspace.shared.fullPath(forApplication: name),
                            installed: installed(), identity: identity)
    }

    /// The apps in the usual folders and one folder down (such as /Applications/Utilities), each by its file name
    /// and by the name macOS shows.
    private static func installed() -> [NamedApp] {
        let files = FileManager.default
        let folders = ["/Applications", "/System/Applications", "/System/Library/CoreServices/Applications",
                       files.homeDirectoryForCurrentUser.path + "/Applications"]
        func inside(_ folder: String) -> [String] {
            ((try? files.contentsOfDirectory(atPath: folder)) ?? []).sorted().map { "\(folder)/\($0)" }
        }
        let paths = folders.flatMap(inside).flatMap { $0.hasSuffix(".app") ? [$0] : inside($0) }
        return paths.filter { $0.hasSuffix(".app") }.flatMap { path in
            [URL(fileURLWithPath: path).lastPathComponent, files.displayName(atPath: path)].map {
                NamedApp(name: $0.hasSuffix(".app") ? String($0.dropLast(4)) : $0, path: path)
            }
        }
    }

    /// The running app of that name, by the same rule: the exact name first.
    private static func find(_ name: String, among running: [NSRunningApplication]) throws -> NSRunningApplication? {
        if let exact = running.first(where: { $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame }) {
            return exact
        }
        // An installed app has exactly this name: it is the one meant, and it is not running.
        guard NSWorkspace.shared.fullPath(forApplication: name) == nil else { return nil }
        let names = running.map { NamedApp(name: $0.localizedName ?? "", path: $0.bundleURL?.path ?? "pid \($0.processIdentifier)") }
        guard let app = try AppNames.match(name, in: names) else { return nil }
        return names.firstIndex(of: app).map { running[$0] }
    }

    /// The app that has the keyboard. NSWorkspace only learns of a switch when the run loop turns.
    static func frontmost() -> pid_t {
        CFRunLoopRunInMode(.defaultMode, 0.005, false)
        return NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
    }

    private static func name(of pid: pid_t) -> String {
        NSRunningApplication(processIdentifier: pid)?.localizedName ?? "another app"
    }

    private static func open(app: String, announced: Bool, targeted: Bool, lastLocal: Bool) async throws {
        precondition(!checkOnly, "--check-only never sends")
        let bundle = URL(fileURLWithPath: try path(of: app)).resolvingSymlinksInPath()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let running = try await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
        let matched = AppNames.opened(bundle, running: running.bundleURL)
        if strict || targeted, !matched {
            throw VNCTransportError("opened app does not match \(app)")
        }
        try await settle(on: running.processIdentifier, named: app, targeted: targeted, lastLocal: lastLocal)
        if pinned, frontmost() == running.processIdentifier, matched {
            observedStep = "open"
        }
        if announced { print("open \"\(running.localizedName ?? app)\" ok") }
        sayHeard("opened", running.localizedName ?? app)
    }

    private static func sayHeard(_ done: String, _ name: String) {
        guard let soundedApp else { return }
        print("Heard “\(soundedApp.heard)”, \(done) “\(FocusGuard.quoteLine(name))”")
    }

    private static func regular() -> [NSRunningApplication] {
        CFRunLoopRunInMode(.defaultMode, 0.005, false)
        return NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
    }

    private static func running(named name: String) throws -> NSRunningApplication {
        if let soundedApp, soundedApp.app.name == name {
            // By the app itself: its file may be called something else than what macOS shows.
            let id = identity(soundedApp.app)
            guard let found = regular().first(where: { $0.bundleURL?.path == soundedApp.app.path || $0.bundleIdentifier == id })
            else { throw VNCUsageError("\(AppNames.missing(soundedApp.heard)); \"\(name)\" sounds like it and is not running") }
            return found
        }
        guard let found = try find(name, among: regular()) else { throw VNCUsageError("\(name) is not running") }
        return found
    }

    /// Like the front app, this is only up to date once the run loop has turned.
    private static func isHidden(_ app: NSRunningApplication) -> Bool {
        CFRunLoopRunInMode(.defaultMode, 0.005, false)
        return app.isHidden
    }

    /// Hiding never opens the app. A pinned run does not follow to whatever comes forward instead.
    private static func hide(app name: String) async throws {
        precondition(!checkOnly, "--check-only never sends")
        let target = try running(named: name)
        // hide() answers false from a command line tool even when it works, so the app is asked instead.
        _ = target.hide()
        try await pause(0.4)
        guard isHidden(target) else { throw VNCTransportError("could not hide \(name)") }
        if !pinned, expected == target.processIdentifier { expected = frontmost() }
        print("hide \"\(target.localizedName ?? name)\" ok")
        sayHeard("hid", target.localizedName ?? name)
    }

    /// Moves and sizes the front app's window. Nothing is typed or clicked.
    private static func place(_ to: Placement, undo: inout WindowUndo, remember: Bool) async throws {
        precondition(!checkOnly, "--check-only never sends")
        try checkFront()
        let owner = name(of: expected)
        let app = AXUIElementCreateApplication(expected)
        let program = "\(NSRunningApplication(processIdentifier: expected)?.bundleIdentifier ?? owner) \(expected)"
        let away = "\(program) minimized"
        var frames = WindowFrames.load()
        let focused = windowItself(element(attribute(app, kAXFocusedWindowAttribute)))
        if to.name == "restore" {
            // A minimized window is not the focused one: the app may have others, and Finder has its desktop.
            let minimized = (attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? [])
                .filter { attribute($0, kAXMinimizedAttribute) as? Bool == true }
            let placed = focused.map { frames[Self.key(of: $0, in: program)] != nil } ?? false
            if let index = WindowFrames.toBringBack(minimized.map(frame(of:)), lastAway: frames[away], placed: placed) {
                guard AXUIElementSetAttributeValue(minimized[index], kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success
                else { throw VNCTransportError("\(owner) would not bring its window back") }
                frames[away] = nil
                WindowFrames.save(frames, keeping: away)
                return print("window \(to.name) ok")
            }
        }
        guard let window = focused else { throw VNCTransportError("\(owner) has no window to move") }
        let key = Self.key(of: window, in: program)
        func record(_ before: CGRect?, _ after: CGRect?, special: String? = nil) throws {
            guard remember, let before, let after, key != program, let number = key.split(separator: " ").last.flatMap({ Int($0) }) else { return }
            undo.moves.append(.init(pid: expected, number: number, before: before, after: after, special: special))
            try undo.save()
        }
        let full = attribute(window, "AXFullScreen") as? Bool == true
        if to.name == "exit-fullscreen", !full { throw VNCTransportError("the window is not full screen") }
        if to.name == "fullscreen" || to.name == "exit-fullscreen" {
            let value: CFBoolean = full ? kCFBooleanFalse : kCFBooleanTrue
            let original = frame(of: window)
            let before = full ? nil : original
            guard AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, value) == .success
            else { throw VNCTransportError("\(owner)'s window has no full screen") }
            if remember {
                try await pause(0.8)
                try record(original, frame(of: window), special: full ? "exit-fullscreen" : "fullscreen")
            }
            // macOS may put the window somewhere else when it leaves full screen; "restore" then goes back.
            if let before {
                frames[key] = before
                WindowFrames.save(frames, keeping: key)
            }
            return print("window \(to.name) ok")
        }
        if to.name == "minimize" {
            let before = frame(of: window)
            guard AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
            else { throw VNCTransportError("\(owner) would not minimize its window") }
            try record(before, before, special: "minimize")
            frames[away] = before
            WindowFrames.save(frames, keeping: away)
            return print("window \(to.name) ok")
        }
        if full { throw VNCTransportError("the window is full screen; say full screen to leave it first") }
        guard let origin = point(window, kAXPositionAttribute), let size = extent(window)
        else { throw VNCTransportError("\(owner) has no window to move") }
        let screens = NSScreen.screens
        guard let primary = screens.first else { throw VNCTransportError("there is no screen") }
        // AppKit counts from the bottom of the main screen, accessibility from its top.
        let areas = screens.map { screen in
            let visible = screen.visibleFrame
            return CGRect(x: visible.minX, y: primary.frame.maxY - visible.maxY, width: visible.width, height: visible.height)
        }
        let before = CGRect(origin: origin, size: size)
        let target: CGRect
        if to.name == "restore" {
            guard let saved = frames[key] else { throw VNCTransportError("there is no earlier place for \(owner)'s window") }
            // The display it was on may be gone.
            target = areas.contains { $0.intersects(saved) } ? saved : Placement.inside(saved, areas: areas)
        } else {
            guard let frame = to.frame(for: before, areas: areas)
            else { throw VNCTransportError("there is no other display") }
            target = frame
        }
        // Size, place, size again: an app may hold the size back while the window would not fit where it is.
        set(window, size: target.size)
        set(window, position: target.origin)
        set(window, size: target.size)
        if frame(of: window) != target { try await pause(0.2) }
        guard var now = frame(of: window) else { throw VNCTransportError("Could not verify \(owner)'s window") }
        // An app may keep its window larger than asked: then it is moved back onto the screen it was sent to.
        if to.name != "restore", now.width > target.width || now.height > target.height,
           let area = areas.first(where: { $0.contains(CGPoint(x: target.midX, y: target.midY)) }) {
            let fitted = Placement.inside(now, areas: [area])
            if fitted != now {
                set(window, position: fitted.origin)
                now = frame(of: window) ?? now
            }
        }
        guard now != before || Placement.near(before, target) else {
            throw VNCTransportError("\(owner) would not move its window")
        }
        // Said twice, the place before the first time is still the one to go back to.
        if now != before {
            frames[key] = before
            frames[away] = nil
            WindowFrames.save(frames, keeping: key)
        }
        if to.name != "restore" { try record(before, now) }
        print("window \(to.name) ok" + (Placement.near(now, target) ? "" : ", but \(owner) did not take all of it"))
    }

    /// Never pick the focused window as a substitute. Both the window server and AX must agree uniquely.
    private static func windowUndo(_ pid: pid_t) -> WindowUndo {
        WindowUndo(front: pid, bundle: pid > 0 ? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier : nil)
    }

    private static func putBack(_ undo: WindowUndo) async throws {
        var restored = 0
        for move in undo.moves.reversed() {
            let owner = name(of: move.pid)
            let stack = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
            let candidates = stack.filter {
                $0[kCGWindowOwnerPID as String] as? pid_t == move.pid && $0[kCGWindowLayer as String] as? Int == 0 &&
                    WindowFrames.same(bounds(of: $0), move.after)
            }
            let app = AXUIElementCreateApplication(move.pid)
            guard candidates.count == 1, let number = candidates.first?[kCGWindowNumber as String] as? Int,
                  let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else {
                print("Skipped \(owner): window missing, moved or ambiguous")
                continue
            }
            let matches = windows.filter { frame(of: $0) == move.after }
            guard matches.count == 1, let window = matches.first, let current = frame(of: window),
                  move.matches(pid: move.pid, number: number, frame: current),
                  (attribute(window, kAXMinimizedAttribute) as? Bool == true) == (move.special == "minimize"),
                  (attribute(window, "AXFullScreen") as? Bool == true) == (move.special == "fullscreen") else {
                print("Skipped \(owner): window changed")
                continue
            }
            if let special = move.special {
                let key = special == "minimize" ? kAXMinimizedAttribute : "AXFullScreen"
                let value: CFBoolean = special == "exit-fullscreen" ? kCFBooleanTrue : kCFBooleanFalse
                guard AXUIElementSetAttributeValue(window, key as CFString, value) == .success else { continue }
                if special != "minimize" { try await pause(0.8) }
            }
            if move.special != "exit-fullscreen" {
                set(window, size: move.before.size)
                set(window, position: move.before.origin)
                set(window, size: move.before.size)
            }
            if frame(of: window) != move.before { try await pause(0.2) }
            if frame(of: window).map({ Placement.near($0, move.before) }) == true { restored += 1 }
            else { print("\(owner) would not take its original frame") }
        }
        if let app = NSRunningApplication(processIdentifier: undo.front),
           undo.sameFront(bundle: app.bundleIdentifier, launched: app.launchDate) {
            if !app.activate(options: []) { print("Could not bring the original app forward") }
        } else {
            print("The original app is no longer available")
        }
        print(restored == undo.moves.count ? "restore ok" : "Restored \(restored) of \(undo.moves.count) windows; others changed or refused")
    }

    /// The window a sheet hangs on, for the sheet that has the keyboard; nil for what is no window, such as Finder's desktop.
    private static func windowItself(_ focused: AXUIElement?) -> AXUIElement? {
        var node = focused
        for _ in 0..<5 {
            guard let now = node else { return nil }
            if role(now) == kAXWindowRole { return now }
            guard role(now) == kAXSheetRole else { return nil }
            node = element(attribute(now, kAXParentAttribute))
        }
        return nil
    }

    /// Each window has an earlier place of its own. macOS numbers windows; the one in front with this frame is it.
    private static func key(of window: AXUIElement, in program: String) -> String {
        let box = frame(of: window)
        let number = windows().first { entry in
            entry[kCGWindowOwnerPID as String] as? pid_t == expected && entry[kCGWindowLayer as String] as? Int == 0
                && box.map { WindowFrames.same($0, bounds(of: entry)) } ?? false
        }?[kCGWindowNumber as String] as? Int
        return number.map { "\(program) \($0)" } ?? program
    }

    private static func point(_ window: AXUIElement, _ name: String) -> CGPoint? {
        guard let value = axValue(attribute(window, name)) else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value, .cgPoint, &point) ? point : nil
    }

    private static func extent(_ window: AXUIElement) -> CGSize? {
        guard let value = axValue(attribute(window, kAXSizeAttribute)) else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value, .cgSize, &size) ? size : nil
    }

    private static func set(_ window: AXUIElement, position: CGPoint) {
        var position = position
        guard let value = AXValueCreate(.cgPoint, &position) else { return }
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
    }

    private static func set(_ window: AXUIElement, size: CGSize) {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return }
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
    }

    /// Whether the app now in front is surely the one the address opened in.
    private static func open(url: URL, in browser: String?) async throws -> Bool {
        precondition(!checkOnly, "--check-only never sends")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let before = frontmost()
        let page = page(of: before)
        let running: NSRunningApplication
        if let browser {
            let bundle = URL(fileURLWithPath: try path(of: browser)).resolvingSymlinksInPath()
            running = try await NSWorkspace.shared.open([url], withApplicationAt: bundle, configuration: configuration)
        } else if pinned {
            // The guard assumes an HTTP(S) open targets the browser, not an app claiming a universal link.
            guard let browser = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.invalid")!)
            else { throw VNCTransportError("cannot identify the default browser") }
            running = try await NSWorkspace.shared.open([url], withApplicationAt: browser, configuration: configuration)
        } else {
            running = try await NSWorkspace.shared.open(url, configuration: configuration)
        }
        if Browsers.isKnown(running.bundleIdentifier) {
            try await settle(on: running.processIdentifier, named: running.localizedName ?? "the browser")
        } else {
            guard try await settle(behind: running, before: before, page: page, url: url) else {
                print("open \(url.absoluteString) \(Browsers.unsure)")
                return false
            }
        }
        if pinned, frontmost() == expected, Self.page(of: expected).last == url.absoluteString {
            observedStep = "open"
        }
        print("open \(url.absoluteString) ok")
        return true
    }

    /// The app's front window, its title and the address in it, which change when an address opens in it.
    private static func page(of pid: pid_t) -> [String] {
        let number = windows().first {
            $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0
        }?[kCGWindowNumber as String] as? Int
        let window = element(attribute(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute))
        return ["\(number ?? 0)", window.flatMap { attribute($0, kAXTitleAttribute) as? String } ?? "", window.flatMap(address) ?? ""]
    }

    /// The address of the web page in the window, as the page has it: Safari's windows do not tell.
    private static func address(in window: AXUIElement) -> String? {
        address(in: window, until: Date().addingTimeInterval(0.3))
    }

    private static func address(in window: AXUIElement, until deadline: Date) -> String? {
        var queue = [window]
        var next = 0
        while next < queue.count, next < 600, Date() < deadline {
            let node = queue[next]
            next += 1
            guard role(node) == "AXWebArea" else {
                queue += children(node)
                continue
            }
            if let url = attribute(node, kAXURLAttribute) as? URL { return url.absoluteString }
        }
        return nil
    }

    /// The app that takes addresses is no browser, and may only hand them on to one (URL Router, Choosy, Velja): waits
    /// for the app the address ended up in. False when that may still be another one.
    private static func settle(behind handler: NSRunningApplication, before: pid_t, page: [String], url: URL) async throws -> Bool {
        let deadline = Date().addingTimeInterval(8)
        var front = frontmost()
        var since = Date()
        var changed = false
        while true {
            let now = frontmost()
            if now != front { (front, since) = (now, Date()) }
            if now == before, !changed {
                let there = self.page(of: now)
                if Browsers.opened(url, was: page, now: there) { (changed, since) = (true, Date()) }
            }
            let bundle = NSRunningApplication(processIdentifier: now)?.bundleIdentifier
            if let wait = Browsers.settles(after: bundle, wasThere: now == before, changed: changed,
                                            isHandler: now == handler.processIdentifier),
                Date().timeIntervalSince(since) >= wait
            {
                try await settle(on: now, named: name(of: now))
                return Browsers.isSure(bundle, wasThere: now == before, changed: changed)
            }
            guard Date() < deadline else {
                throw VNCTransportError("\(handler.localizedName ?? "the default browser") took the address, but no browser came to the front")
            }
            try await pause(0.05)
        }
    }

    /// Waits until the app is in front with a window to type into. An app may have none, and that is fine.
    private static func settle(on pid: pid_t, named name: String, targeted: Bool = false, lastLocal: Bool = false) async throws {
        let deadline = Date().addingTimeInterval(8)
        while frontmost() != pid {
            guard Date() < deadline else { throw VNCTransportError("\(name) did not come to the front") }
            try await pause(0.05)
        }
        let windows = Date().addingTimeInterval(2)
        if targeted {
            expected = pid
            repeat {
                try checkFront()
                if let focused = focusedFrame(of: pid), !focused.isEmpty,
                   ownWindows(of: pid).contains(focused) {
                    try checkFront()
                    return
                }
                try await pause(0.05)
            } while Date() < windows
            throw VNCTransportError("\(name) has no focused window in front")
        }
        while !hasWindow(pid), Date() < windows { try await pause(0.05) }
        expected = pid
        if lastLocal { try checkFront() } else { try await pause(0.25) }
    }

    private static func hasWindow(_ pid: pid_t) -> Bool { !ownWindows(of: pid).isEmpty }

    private static func ownWindows(of pid: pid_t) -> [CGRect] {
        windows().filter {
            $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0
        }.map(bounds)
    }

    private static func frontWindow(of pid: pid_t) -> CGRect? {
        AgentPicture.front(of: ownWindows(of: pid), focused: focusedFrame(of: pid))
    }

    private static func focusedFrame(of pid: pid_t) -> CGRect? {
        limitAccessibility()
        return element(attribute(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute)).flatMap(frame(of:))
    }

    // MARK: Steps

    /// Count only the wait not already hidden by the accessibility walk.
    private static func firstFilter(_ list: () async throws -> Shareable) async throws {
        let waiting = ContinuousClock.now
        let content = try await list().content
        stages.picture(.windows, since: waiting)
        let making = ContinuousClock.now
        looked = try look(at: content).filter
        stages.picture(.filter, since: making)
    }

    /// Only the opening look gets these laps. Leave the agent's separate crop and every
    /// later look on the original path, with no timing work between the last look and down.
    private static func firstCapture(only area: Framebuffer.Rect? = nil) async throws -> Framebuffer {
        let part: CGRect
        if let area {
            part = CGRect(x: Double(area.x) / scale, y: Double(area.y) / scale,
                          width: Double(area.width) / scale, height: Double(area.height) / scale)
        } else {
            guard !agentClick else { return try await capture() }
            try await firstFilter { try await Shareable.now() }
            inset = .zero
            part = CGRect(origin: .zero, size: displaySize)
        }
        guard let looked else { throw VNCTransportError("cannot read the screen") }
        let taking = ContinuousClock.now
        let image = try await picture(looked, of: part.offsetBy(dx: inset.x, dy: inset.y))
        stages.picture(.shot, since: taking)
        let drawing = ContinuousClock.now
        let pixels = try frame(of: image)
        stages.picture(.pixels, since: drawing)
        return pixels
    }

    /// The last two pictures and their text: telling a new match from an old one reads the previous picture again.
    private static var seen: [(frame: Framebuffer, lines: [OCRLine])] = []

    /// With WRANGLE_CLICK_TRACE=1: the stages of the mouse way, each from the end of the one before. Never a name.
    static var stages = PressTrace()
    static var lapped = Date()

    static func lap(_ stage: String) {
        let now = Date()
        stages.add(stage, Int((now.timeIntervalSince(lapped) * 1000).rounded()))
        lapped = now
    }

    /// The picture the step's words were looked up in last.
    private static var latest: Framebuffer? {
        didSet { pictureAt = .now }
    }
    private static var pictureAt = ContinuousClock.now
    private struct OldPicture: Error {}

    /// Pinned before taking the picture, through hover and the final hit test. Never fall back to
    /// a name, the document behind a context menu or a replacement menu at the same spot.
    private static var picturedMenus: [(number: Int, box: CGRect)] = []
    private static var agentClick = false
    /// The keeper normally leaves the pointer up between steps. Don't leave it pointing at a refused click.
    private static var showingTarget = false
    /// Origin of the picture within its display, in points. Strip captures are relative to that display.
    private static var inset = CGPoint.zero

    private static func readMenu(_ frame: Framebuffer) async throws -> [OCRLine] {
        var lines: [OCRLine] = []
        for (_, box) in picturedMenus {
            guard let area = OpenMenu.area(box, display: display, scale: scale), area.inside(width: frame.width, height: frame.height) else { continue }
            let rows = try await WrangleVNC.recognizeText(frame.cropped(to: area))
            lines += Close.placed(rows, in: area)
        }
        return lines
    }

    private static var rowQuery: String?
    private static var joinedRow = false

    /// Two boxes on the same baseline could be separate controls. Only join static text in the very same row.
    private static func row(of line: OCRLine) -> AXUIElement? {
        let point = CGPoint(x: origin.x + Double(line.x + line.w / 2) / scale, y: origin.y + Double(line.y + line.h / 2) / scale)
        var node = hitElement(at: point)
        for _ in 0..<6 {
            guard let current = node, let kind = role(current) else { return nil }
            if kind == "AXRow" || kind == "AXCell" { return current }
            guard kind == "AXStaticText" || kind == "AXGroup" else { return nil }
            node = element(attribute(current, kAXParentAttribute))
        }
        return nil
    }

    static func read(_ frame: Framebuffer) async throws -> [OCRLine] {
        let lines = try await readLines(frame)
        guard let rowQuery, picturedMenus.isEmpty, SystemDialogs.shown == nil else { return lines }
        let pairs = VNCSays.adjacent(rowQuery, in: lines) { left, right in
            guard let a = row(of: left), let b = row(of: right) else { return false }
            return CFEqual(a, b)
        }
        if !pairs.isEmpty { joinedRow = true }
        return lines + pairs
    }

    /// All of it, unless one of the last two pictures was the very same or only an open menu may be clicked.
    private static func readLines(_ frame: Framebuffer) async throws -> [OCRLine] {
        let same = { (known: Framebuffer) in
            known.width == frame.width && known.height == frame.height && known.pixels == frame.pixels
        }
        if let known = seen.first(where: { same($0.frame) }) { return known.lines }
        let lines: [OCRLine]
        if !picturedMenus.isEmpty {
            lines = try await readMenu(frame)
        } else if agentClick, !keepPictureBounds, SystemDialogs.shown == nil, let old = seen.first,
                  let band = AgentPicture.changedBand(old.frame, frame, lines: old.lines, margin: Int(40 * scale)) {
            let same = old.lines.filter { $0.y + $0.h <= band.y || $0.y >= band.y + band.height }
            let fresh = try await WrangleVNC.recognizeText(frame.cropped(to: band))
            lines = same + Close.placed(fresh, in: band)
            lap("read strip")
        } else {
            lines = try await WrangleVNC.recognizeText(frame)
        }
        seen = Array(([(frame, lines)] + seen).prefix(2))
        return lines
    }

    /// Where the words are on the screen now, read as the mouse way reads them: that way then has this picture's text.
    static func written(_ query: String) async throws -> [Written] {
        VNCSays.places(query: query, in: try await read(try await capture())).map { place in
            Written(box: CGRect(x: origin.x + Double(place.x) / scale, y: origin.y + Double(place.y) / scale,
                                width: Double(place.w) / scale, height: Double(place.h) / scale), alone: place.exact)
        }
    }

    struct Moved: Error {
        let to: pid_t
        var covers = false
    }

    private static func run(_ part: LocalPart, before rest: [LocalPart]) async throws -> Bool {
        switch part {
        case .steps(let steps, let first): return try await carryOut(steps, first: first, later: rest)
        case .wheel(let to, let by, let number):
            inputSent = false
            do {
                let note = try await wheel(to, by: by, last: rest.isEmpty)
                print("step \(number) scroll \(to.rawValue) ok" + (note.map { ", \($0)" } ?? ""))
                return true
            } catch let moved as Moved {
                stopped(at: number, by: moved)
                return false
            }
        case .select(let wanted, let number):
            inputSent = false
            do {
                let note = try await select(wanted)
                if let note, LocalBatch.stopsAfterUnchecked(rest, single: strict) {
                    print("step \(number) select \(wanted.words) STOPPED: selected, \(note)")
                    return false
                }
                print("step \(number) select \(wanted.words) ok" + (note.map { ", \($0)" } ?? ""))
                try await pause(0.1)
                return true
            } catch let moved as Moved {
                stopped(at: number, by: moved)
                return false
            }
        default: return true
        }
    }

    static func stopped(at number: Int, by moved: Moved) {
        print("step \(number) STOPPED: \(name(of: moved.to)) "
            + (moved.covers ? "is in the way" : "came to the front instead of \(name(of: expected))"))
    }

    /// Nothing of the run was sent yet: a yes carries it out again from its start.
    static var opening = true

    /// What to add to the line about the step just sent.
    private static var remark: String?

    /// The steps just run stopped at their first one, whose words are nowhere or in several places, by the names of
    /// controls too, with no check in the way: nothing was sent.
    static var unfound = false
    private static var absentInFront = false

    /// `previous`: the picture from before the direct press that came right before these steps.
    static func run(_ steps: [VNCBatchStep], first: Int, previous: Framebuffer? = nil) async throws -> Bool {
        let needsPictures = looks(.steps(steps, first: first))
        if needsPictures { SystemDialogs.begin(steps, front: expected) }
        if strict || localQuestion, steps.count == 1, case .click = steps[0].action {
            agentClick = true
            if !onlyClick { Task.detached { _ = try? await WrangleVNC.recognizeText(Framebuffer(width: 240, height: 80)) } }
        }
        if agentClick, case .click(.says(let query), _, _) = steps[0].action { rowQuery = query }
        defer { agentClick = false; rowQuery = nil; joinedRow = false }
        if agentClick, case .click(_, _, let count) = steps[0].action, SystemDialogs.root == nil, nativeMenu().open {
            guard count == 1 else { throw blocked("pick a menu item with a single click") }
            picturedMenus = menuWindows()
            guard !picturedMenus.isEmpty else { throw changed }
            seen = []
        }
        defer {
            if !picturedMenus.isEmpty { seen = []; picturedMenus = [] }
        }
        onceWindow = needsPictures && onlyClick && !carefulClicks ? clickWindow() : nil
        defer { onceWindow = nil }
        let before = needsPictures ? try await firstCapture() : Framebuffer(width: 1, height: 1)
        // A toolbar icon will not acquire a printed label by waiting two seconds. A page or a menu that may
        // still be opening still gets the full wait. The ordinary name, picture and control checks follow.
        if opening, first == 1, agentClick, !afterRightClick, picturedMenus.isEmpty, SystemDialogs.shown == nil,
            let bundle = NSRunningApplication(processIdentifier: expected)?.bundleIdentifier,
            ["com.apple.Notes", "com.apple.finder", "com.apple.TextEdit"].contains(bundle),
            case .click(.says(let words), 1, 1) = steps[0].action {
            certainName = words
        }
        lap("picture")
        var number = first - 1
        remark = nil
        latest = needsPictures ? before : nil
        // Without its dialog a yes is worth nothing, and the words must not be looked for anywhere else.
        if answered, SystemDialogs.isGone(front: expected) { throw SystemDialogs.gone }
        do {
            let outcome = try await VNCBatchRunner.run(
                steps: steps, baseline: before, previousStepFrame: previous, state: nil, lastPointer: nil, firstNumber: first,
                send: { step, targets in
                    number += 1
                    if number > first { opening = false }
                    remark = nil
                    // Several places alike have the picture before read last; the checks need the one just looked at.
                    if case .click = step.action, let latest { onScreen = try await read(latest) }
                    do {
                        if preparing {
                            guard let target = targets.first, checkOnly else { throw changed }
                            try await prepareClick(step, target: target)
                        }
                        if checkOnly { throw CheckedOnly(reasons: try await preInput(step, to: targets.first)) }
                        try await send(step, to: targets.first)
                    } catch {
                        if preparing, !checkOnly, !isDown, !inputSent {
                            if !localQuestion { ClickAnswer.notPressed() }
                            // A reason or hover check can stop us before the final identity check.
                            // Never offer local fallback on a replacement, takeover or cancelled question.
                            if localQuestion, (error as? VNCTransportError)?.message == changed.message {
                                try verifyPrepared?(hasArrived)
                            }
                        }
                        throw error
                    }
                    SystemDialogs.end()
                },
                refresh: {
                    let frame = try await capture()
                    latest = frame
                    return frame
                },
                pace: { step in try await pause(step.wait ?? 0.2) },
                report: { print(SystemDialogs.explain($0, front: expected)) },
                recognize: { frame in
                    lap("look")
                    onScreen = try await read(frame)
                    lap("read")
                    return onScreen
                },
                remark: { remark },
                reviewExact: reviewWebText || (strict && onlyClick && !checkOnly && allowedAsks.isEmpty && SystemDialogs.shown == nil),
                named: {
                    lap("waited")
                    defer { lap("names") }
                    let found = try await findNamed($0, number: $1, places: $2)
                    absentInFront = found.absentInFront(textMatches: $2)
                    return found
                }, certainName: opening ? certainName : nil,
                singleRead: opening && onlyClick && !strict && otherApps != nil && menuWindows().isEmpty && SystemDialogs.shown == nil)
            // Not after a yes, which was to this very step, nor with a password prompt up: that is the user's alone.
            // Nor after a direct press before it: whoever takes over would do that again.
            unfound = outcome.unresolved && outcome.completed == 0 && opening && allowedAsks.isEmpty
                && !SystemDialogs.passwordPrompt(front: expected)
            if outcome.stoppedAt == nil, let (heard, name) = NamedElements.sounded { print(NamedElements.heard(heard, clicked: name)) }
            if unfound, !NamedElements.near.isEmpty, let near = try? JSONEncoder().encode(NamedElements.near) {
                print("Sounds like: \(String(decoding: near, as: UTF8.self))")
            }
            return outcome.stoppedAt == nil
        } catch let restart as WebReach.Restart {
            defer { WebReach.scrolled = nil }
            guard let step = steps.first, case .click(.says(let query), _, _) = step.action else { throw changed }
            var done = false
            defer { if !done { print("Scrolled; left the page there.") } }
            WebReach.scrolled?.remember(query, lines: try await read(restart.picture), display: display, scale: scale)
            lap("read after scroll")
            // Only the ordinary, fully checked name path, never a fallback to a replacement at the same spot.
            guard let result = try await clickByName(query, step, number: first) else { throw changed }
            done = result
            return result
        } catch let moved as Moved {
            stopped(at: number, by: moved)
            return false
        } catch let checked as CheckedOnly {
            guard checked.reasons.isEmpty else { throw AskFirst(checked.reasons) }
            print("step \(number) nothing to ask; not sent")
            return true
        }
    }

    private static var display: CGRect { CGRect(origin: origin, size: displaySize) }

    // MARK: By name first

    /// The control a click found by its name, where only the text on it was read: what `glide` compares with.
    private struct Close {
        let query: String
        let wordless: Bool
        let requiresWhole: Bool
        let labelPoint: CGPoint?
        /// In pixels of the whole picture.
        let box: CGRect
        let small: Framebuffer.Rect
        let strip: Framebuffer.Rect
        /// The strip before the mouse came.
        let first: Framebuffer
        /// What its small part says.
        var lines: [OCRLine] = []
        var numberAddress: URL?
        var link: LinkHover.Pin?
        var part: Framebuffer.Rect { .init(x: small.x, y: 0, width: small.width, height: small.height) }

        /// The text of the small part, once nothing about it is in doubt.
        @MainActor func read(_ strip: Framebuffer, resized: CGRect? = nil, isolate: Bool = false) async throws -> [OCRLine] {
            let picture = strip.cropped(to: part)
            // Text that cannot be read is no refusal: the other way reads it anew.
            let inside = (resized ?? box).offsetBy(dx: -Double(small.x), dy: -Double(small.y))
            guard let crop = requiresWhole || isolate ? NamesFirst.isolated(inside, in: picture) : picture,
                let lines = try? await WrangleVNC.recognizeText(crop) else { throw NamesDecline.unread }
            if let why = NamesFirst.doubts(query, lines: lines, picture: picture, box: inside, scale: scale,
                                           wordless: wordless, labelPoint: labelPoint, requiresWhole: requiresWhole || isolate,
                                           numberedLink: numberAddress.map { LinkHover.safe(lines.map(\.text), address: $0, strict: strict) } ?? false) {
                guard let link, resized == nil,
                    LinkHover.canReuse(why, query: query, was: self.lines, now: lines, address: link.address, strict: strict,
                                       box: box.offsetBy(dx: 0, dy: -Double(self.strip.y)), scale: scale,
                                       cropX: small.x, before: first, after: strip)
                else { throw why }
                // Use the verified word boxes, not Vision's new bounds for identical letters.
                link.reused = true
                return self.lines
            }
            return lines
        }

        /// Those lines where they are in the whole picture.
        func placed(_ lines: [OCRLine]) -> [OCRLine] { Self.placed(lines, in: small) }

        static func placed(_ lines: [OCRLine], in small: Framebuffer.Rect) -> [OCRLine] {
            lines.map { line in
                var line = line
                line.x += small.x
                line.y += small.y
                line.words = line.words.map { word in
                    var word = word
                    word.x += small.x
                    word.y += small.y
                    return word
                }
                return line
            }
        }
    }
    private static let carefulClicks = ProcessInfo.processInfo.environment["WRANGLE_CAREFUL_CLICKS"] == "1"
    private struct ClickWindow {
        let window: AXUIElement
        let bounds: CGRect
        let cursor: CGPoint
    }
    private static func clickWindow() -> ClickWindow? {
        let app = AXUIElementCreateApplication(expected)
        guard let window = element(attribute(app, kAXFocusedWindowAttribute)), let bounds = frame(of: window),
            let cursor = MacCursor.place, !MacCursor.pressed else { return nil }
        return ClickWindow(window: window, bounds: bounds, cursor: cursor)
    }
    /// Only the child that resolved the words can use this answer. Never send its challenge to the model.
    private static func prepareClick(_ step: VNCBatchStep, target: VNCBatchPoint) async throws {
        let reasons = try await preInput(step, to: target)
        lap("check")
        // The ordinary check is complete even if we cannot keep this element for a fast answer.
        let ordinary = CheckedOnly(reasons: reasons)
        let point = CGPoint(x: origin.x + Double(target.x) / scale, y: origin.y + Double(target.y) / scale)
        guard let window = onceWindow, let picture = latest, SystemDialogs.shown == nil, picturedMenus.isEmpty,
              let strip = ClickPlace.strip(target, lines: onScreen, width: picture.width, height: picture.height,
                                           step: Int(scale.rounded(.up))),
              let hit = hitElement(at: point), let box = frame(of: hit), box.contains(point),
              let path = ancestors(of: hit, limit: 200), !path.isEmpty else { throw ordinary }
        guard let originalRole = role(hit) else { throw ordinary }
        let words = controlTexts(of: hit)
        let destination = attribute(hit, kAXURLAttribute) as? URL
        let urls = path.map { attribute($0, kAXURLAttribute) as? URL }
        if Browsers.isKnown(NSRunningApplication(processIdentifier: expected)?.bundleIdentifier) {
            guard let page = path.firstIndex(where: { role($0) == "AXWebArea" }), urls[page] != nil else { throw ordinary }
        }
        let geometry = (origin, scale)
        let parent = getppid()
        let challenge = UUID().uuidString
        let deadline = ContinuousClock.now + .seconds(60)
        var answeredAt: CGPoint?
        let verify: (Bool) throws -> Void = { moved in
            try checkFront()
            guard geometry == (origin, scale), let now = clickWindow(),
                  CFEqual(window.window, now.window), window.bounds == now.bounds,
                  SystemDialogs.find(front: expected) == nil,
                  !children(now.window).contains(where: { role($0) == kAXSheetRole }), menuWindows().isEmpty,
                  topWindow(at: point, in: windows()) == expected, let current = hitElement(at: point),
                  CFEqual(hit, current), role(current) == originalRole,
                  controlTexts(of: current) == words,
                  attribute(current, kAXURLAttribute) as? URL == destination,
                  let chain = ancestors(of: current, limit: 200), chain.count == path.count,
                  zip(chain, path).allSatisfy({ CFEqual($0.0, $0.1) }),
                  chain.map({ attribute($0, kAXURLAttribute) as? URL }) == urls else {
                if localQuestion { throw VNCTransportError("the question's target changed; nothing was clicked") }
                throw changed
            }
            if let answeredAt {
                guard !mouse.isTheUsers, !MacCursor.pressed, let cursor = MacCursor.place,
                      PointerHome.still(cursor, sinceAnswer: answeredAt, movedTo: moved ? point : nil) else {
                    throw VNCTransportError("you moved the mouse; nothing was clicked")
                }
            }
            try ClickAnswer.live(parent: parent, until: deadline)
            guard frame(of: current) == box else { throw changed }
        }
        try verify(false)
        lap("prepared")
        try ClickAnswer.wait(challenge, reasons: reasons, local: localQuestion, parent: parent, until: deadline)
        checkOnly = false
        try WindowUndo.clear()
        guard let cursor = MacCursor.place, !MacCursor.pressed else {
            throw VNCTransportError("you moved the mouse; nothing was clicked")
        }
        answeredAt = cursor
        verifyPrepared = verify
        let ink = picture.cropped(to: strip)
        let fresh = try await capture(only: strip)
        guard fresh.width == ink.width, fresh.height == ink.height else { throw changed }
        preparedStrip = { frame in
            geometry == (origin, scale) && picture.width == frame.width && picture.height == frame.height &&
                ClickEffect.reuse(ink, in: frame, strip: strip)
        }
        // send() resets the page cache and recomputes all reasons before moving, then again after hover.
        NamedElements.firstPage = nil
        allowedAsks = reasons
    }

    private static var onceWindow: ClickWindow?
    private static var ordinaryPage = false
    private static var oncePicture: Framebuffer?
    private static var intendedLink: (element: AXUIElement, address: URL, before: URL?)?
    private static var linkChanged = false
    private static var close: Close?
    private static var leadUntil: ContinuousClock.Instant?
    /// The whole screen right before the button of a web click goes down, and the picture before that one.
    private static var lastLook: (picture: Framebuffer, previous: Framebuffer)?
    private static var certainName: String?
    /// The control, in pixels, whose whole name beat longer phrases.
    private static var wholeBox: CGRect?
    private static var webClick = false

    static func endWebClick() {
        NamedElements.firstPage = nil
        webClick = false
        certainName = nil
        hovered = nil
    }
    /// The whole screen with the mouse there already, for `ClickEffect`.
    private static var hovered: (picture: Framebuffer, at: ContinuousClock.Instant)?
    /// The button of this step went down: whatever happens then, nothing clicks again.
    private static var isDown = false
    private static var singleClickEffect: Bool?
    private static var observedStep: String?
    /// The mouse of this step went to the control, so the page may have changed for it.
    private static var hasArrived = false

    /// A plain click on a web page, by the name of the control, when that is certain and what is drawn on it agrees: only
    /// the text on it is read. All checks of a click by the mouse follow. Nil when the screen is to be read as ever;
    /// nothing was clicked then.
    static func clickByName(_ query: String, _ step: VNCBatchStep, number: Int) async throws -> Bool? {
        guard onlyClick, step.number == nil, !strict, misheard == nil, !checkOnly, allowedAsks.isEmpty else { return nil }
        webClick = true
        NamedElements.firstPage = nil
        onceWindow = carefulClicks ? nil : clickWindow()
        defer {
            onceWindow = nil
            latest = nil
            if leadUntil != nil, !isDown { pointer.rest() }
            leadUntil = nil
            (close, hovered, wholeBox) = (nil, nil, nil)
        }
        remark = nil
        (isDown, hasArrived) = (false, false)
        do {
            let target = try await aim(query, step)
            try await send(step, to: target)
            SystemDialogs.end()
            print(VNCBatchReport.stepLine(number: number, step: step, state: nil, stopped: false, point: target)
                + (WebReach.scrolled == nil ? "" : ", scrolled") + (remark.map { ", \($0)" } ?? ""))
            return true
        } catch let why as NamesDecline {
            // Only checks before the button give one.
            guard !isDown else { throw VNCTransportError("clicked, but what is there changed meanwhile") }
            // Read anew, a page that changed under the mouse would only be compared with itself.
            guard !hasArrived else { throw changed }
            NamedElements.picked = nil
            onScreen = []
            if !why.canReadAgain(scrolled: WebReach.scrolled != nil) {
                throw VNCTransportError("\(why.rawValue); nothing was clicked")
            }
            lap("not by name as \(why.rawValue)")
            if why == .notOnPage, !preparing, !afterRightClick, WebReach.scrolled == nil,
               let result = try await pressChrome(query, step: step, number: number) {
                SystemDialogs.end()
                return result
            }
            if why == .offscreen { certainName = query }
            if why == .portrait, WebReach.scrolled == nil, menuWindows().isEmpty,
                !SystemDialogs.passwordPrompt(front: expected) {
                try checkFront()
                unfound = true
                absentInFront = true
                print("step \(number) STOPPED: no control has that name")
                return false
            }
            if why == .contested || why == .competing || wholeBox != nil {
                // Report the same places an ordinal counts, without letting an isolated OCR line
                // override two controls, or a failed check of what the exact one actually draws.
                let places = VNCSays.places(query: query, in: try await read(capture()))
                // Its close picture did not read, but the whole one has just those words on it, and only there.
                if why == .contested, let wholeBox, case .found(let one) = VNCSays.choose(matches: places, previous: []), one.exact,
                    wholeBox.contains(CGPoint(x: one.centerX, y: one.centerY)) {
                    onScreen = []
                    return nil
                }
                // Several in sight are for the user or the agent to tell apart; one that draws something else is not.
                unfound = places.count > 1 && [.contested, .competing].contains(why)
                    && !SystemDialogs.passwordPrompt(front: expected)
                let more = places.count > 1 ? "say which by its number" : "say more of the words"
                print(VNCBatchReport.stepLine(number: number, step: step, state: nil, stopped: true,
                    reason: "STOPPED: more than one control may mean that; \(more)"))
                if places.count > 1 { VNCBatchReport.numberedLines(places).forEach { print($0) } }
                return false
            }
            return nil
        } catch let moved as Moved {
            stopped(at: number, by: moved)
            return false
        }
    }

    /// Finds the control, reads what is drawn on it, and returns where to click.
    private static func aim(_ query: String, _ step: VNCBatchStep) async throws -> VNCBatchPoint {
        // What can be captured is looked up while the page is read. That takes no picture.
        let content = Task.detached { try await Shareable.now() }
        // Load Vision during the accessibility walk, without reading any screen content.
        Task.detached { _ = try? await WrangleVNC.recognizeText(Framebuffer(width: 240, height: 80)) }
        SystemDialogs.begin([step], front: expected)
        guard SystemDialogs.find(front: expected) == nil else { throw NamesDecline.dialog }
        try checkFront()
        let app = AXUIElementCreateApplication(expected)
        // An app that does not answer must not hold up the other way.
        limitAccessibility(to: 0.25)
        wake(app)
        let stack = windows().filter { $0[kCGWindowOwnerPID as String] as? pid_t == expected }.map(bounds)
        let all = MacCursor.displays.reduce(CGRect.null) { $0.union($1) }
        let found = NamedElements.certain(query, in: app, stack: stack, display: all)
        limitAccessibility(to: nil)
        lap("by name")
        let picked = try found.get()
        guard let target = picked.target else { throw NamesDecline.noName }
        do {
            try await firstFilter { try await content.value }
        } catch { throw NamesDecline.noPicture }
        guard SystemDialogs.shown == nil else { throw NamesDecline.dialog }
        guard menuWindows().isEmpty else { throw NamesDecline.menu }
        if let text = picked.beside {
            let lines = try await read(try await firstCapture())
            let points = VNCSays.places(query: query, in: lines).map {
                CGPoint(x: origin.x + Double($0.centerX) / scale, y: origin.y + Double($0.centerY) / scale)
            }
            guard text.accounts(for: points, readingControl: true) else { throw NamesDecline.competing }
        }
        let box = CGRect(x: (target.box.minX - origin.x) * scale, y: (target.box.minY - origin.y) * scale,
                         width: target.box.width * scale, height: target.box.height * scale)
        guard display.contains(target.box),
            let areas = NamesFirst.areas(of: box, scale: scale, width: wholeScreen.width, height: wholeScreen.height)
        else { throw NamesDecline.partShown }
        let point = VNCBatchPoint(x: Int((target.point.x - origin.x) * scale), y: Int((target.point.y - origin.y) * scale))
        let landing = CGPoint(x: origin.x + Double(point.x) / scale, y: origin.y + Double(point.y) / scale)
        // Only the overlay moves. Keep the real mouse where it is until every check passes.
        let moving = ContinuousClock.now
        if pointer.move(to: landing) { leadUntil = .now + .milliseconds(pointer.milliseconds) }
        stages.picture(.pointer, since: moving)
        let strip: Framebuffer
        if onceWindow != nil, picked.ordinary, !target.wordless {
            // One full baseline for the after-click comparison. Read only the original crop.
            guard let picture = try? await firstCapture(only: wholeScreen), areas.strip.inside(width: picture.width, height: picture.height)
            else { throw NamesDecline.noPicture }
            latest = picture
            strip = picture.cropped(to: areas.strip)
        } else {
            let captured = if picked.beside == nil { try? await firstCapture(only: areas.strip) }
                           else { try? await capture(only: areas.strip) }
            guard let captured else { throw NamesDecline.noPicture }
            strip = captured
        }
        lap("strip")
        if target.requiresWhole {
            let neighbours = picked.neighbours.map {
                CGRect(x: ($0.minX - origin.x) * scale, y: ($0.minY - origin.y) * scale - Double(areas.strip.y),
                       width: $0.width * scale, height: $0.height * scale)
            }
            // Do not set wholeBox yet: a full reading of the same word cannot excuse ink outside it.
            let local = box.offsetBy(dx: 0, dy: -Double(areas.strip.y))
            guard !NamesFirst.unexplained(beside: local, in: strip, scale: scale, neighbours: neighbours)
            else { throw NamesDecline.contested }
            wholeBox = box
        }
        let label = CGPoint(x: point.x - areas.small.x, y: point.y - areas.small.y)
        var now = Close(query: query, wordless: target.wordless, requiresWhole: target.requiresWhole,
                        labelPoint: target.requiresLabel || target.requiresWhole ? label : nil,
                        box: box, small: areas.small, strip: areas.strip, first: strip)
        let lines: [OCRLine]
        // Keep the address that qualified this reading until we can compare it with the hit at glide.
        let numberedLink = !target.requiresWhole && !target.wordless && !query.isEmpty && query.allSatisfy(\.isNumber)
            && role(picked.control) == "AXLink"
        now.numberAddress = numberedLink ? attribute(picked.control, kAXURLAttribute) as? URL : nil
        do { lines = try await now.read(strip) } catch NamesDecline.unread where picked.beside != nil {
            // A neighbouring badge can be joined to the title by OCR. All other occurrences
            // were accounted for above. Require an exact, independent reading of this button.
            guard role(picked.control) == "AXButton", picked.ordinary,
                  LookOnce.harmless(picked.texts + [query], address: nil, refused: refused),
                  let own = try? await now.read(strip, isolate: true) else { throw NamesDecline.competing }
            lines = own
        } catch where picked.beside != nil {
            throw NamesDecline.competing
        } catch NamesDecline.unread where target.requiresWhole {
            throw NamesDecline.contested
        } catch NamesDecline.unread {
            if !target.requiresLabel, max(target.box.width, target.box.height) <= 64 { certainName = query }
            throw NamesDecline.unread
        }
        now.lines = lines
        onScreen = now.placed(lines)
        lap("strip read")
        close = now
        NamedElements.picked = picked
        return point
    }

    /// With the mouse there: a new picture of the whole screen.
    private static func compare(with close: Close) async throws -> Framebuffer {
        // The displays may have been arranged anew.
        guard MacCursor.displays.contains(display) else { throw NamesDecline.changed }
        guard let picture = try? await capture(only: wholeScreen) else { throw NamesDecline.noPicture }
        hovered = (picture, .now)
        lap("hover")
        let strip = picture.cropped(to: close.strip)
        if !ClickEffect.alike(close.first, strip) {
            try await reread(strip, of: close)
            lap("strip read again")
        }
        return picture
    }

    /// The strip looks different from the first one: it is read again, and must say the same on the control and beside it.
    private static func reread(_ strip: Framebuffer, of close: Close) async throws {
        guard let picked = NamedElements.picked, let target = picked.target else { throw NamesDecline.changed }
        let point = picked.point
        let x = Int((point.x - origin.x) * scale), y = Int((point.y - origin.y) * scale) - close.strip.y
        // A bold last word may now straddle the old edge. Read the whole word in the same crop.
        var resized: CGRect?
        if let box = frame(of: picked.control), ClickPlace.resized(box, target.box, at: point) {
            resized = CGRect(x: (box.minX - origin.x) * scale, y: (box.minY - origin.y) * scale,
                             width: box.width * scale, height: box.height * scale)
        }
        if close.requiresWhole {
            let box = close.box.offsetBy(dx: 0, dy: -Double(close.strip.y))
            guard resized == nil, NamesFirst.unchangedBeside(box, before: close.first, after: strip) else { throw NamesDecline.changed }
        }
        let lines = try await close.read(strip, resized: resized)
        guard ClickPlace.stillLevel(nil, alike: false, at: VNCBatchPoint(x: x - close.small.x, y: y), was: close.lines, now: lines)
        else { throw NamesDecline.changed }
        if !NamesFirst.alike(close.first, strip, beside: close.part) {
            guard let was = try? await WrangleVNC.recognizeText(close.first), let now = try? await WrangleVNC.recognizeText(strip)
            else { throw NamesDecline.unread }
            guard ClickPlace.stillLevel(nil, alike: false, at: VNCBatchPoint(x: x, y: y), was: was, now: now)
            else { throw NamesDecline.changed }
        }
        onScreen = close.placed(lines)
    }

    private static var reviewWebText: Bool {
        onlyClick && !strict && !checkOnly && misheard == nil && allowedAsks.isEmpty && SystemDialogs.shown == nil
            && Browsers.isKnown(NSRunningApplication(processIdentifier: expected)?.bundleIdentifier)
    }

    /// The words of a click by what the app calls its controls: see NamedElements.
    private static func findNamed(_ query: String, number: Int?, places: [VNCSaysMatch]) async throws -> NamedFind {
        try checkFront()
        let app = AXUIElementCreateApplication(expected)
        limitAccessibility()
        if !picturedMenus.isEmpty {
            return NamedFind(.none, note: "only the open menu was searched", refused: true)
        }
        // The pictures hold a system dialog alone, so the name is that of one of its own buttons.
        if let root = SystemDialogs.root {
            return NamedElements.find(query, number: number, window: root.element, places: places, strict: strict, display: display, scale: scale)
        }
        let asleep = !woken.contains(expected)
        wake(app)
        let reach = onlyClick && !strict && !checkOnly && allowedAsks.isEmpty && misheard == nil && places.isEmpty ? WebReach() : nil
        let look = { last in
            NamedElements.find(query, number: number, in: app, places: places, strict: strict, display: display, scale: scale,
                               bySound: last, reach: last ? reach : nil, reviewText: !places.isEmpty && reviewWebText)
        }
        var found = look(!asleep)
        // A Chromium app asked for the first time builds its tree now.
        if asleep, places.isEmpty, case .none = found.decision {
            try await pause(0.4)
            found = look(true)
        }
        try checkFront()
        try await reach?.scroll(query, in: app, last: latest)
        return found
    }

    /// For a click aimed by name: it must still be there and uncovered, and an agent's is judged by everything the
    /// element says, on top of what is under the point.
    private static func namedReasons(at point: CGPoint) throws -> [String?] {
        guard let picked = NamedElements.picked else { return [] }
        limitAccessibility()
        var hit = hitElement(at: point)
        // An app asked for the first time may not answer at once.
        for _ in 0..<3 where hit == nil {
            usleep(50_000)
            hit = hitElement(at: point)
        }
        let (texts, box) = try NamedElements.check(picked, hit: hit, display: display)
        // The fast path has already checked its own crop. The whole picture is current here, also after glide.
        guard close == nil else { return [] }
        let pixels = CGRect(x: (box.minX - origin.x) * scale, y: (box.minY - origin.y) * scale,
                            width: box.width * scale, height: box.height * scale)
        if picked.target != nil {
            let hits = VNCSays.places(query: picked.query, in: onScreen)
            guard hits.filter({ pixels.contains(CGPoint(x: $0.centerX, y: $0.centerY)) }).count == 1 else { throw changed }
        }
        // WebKit can give even a zero-size link the frame of its containing paragraph.
        if onlyClick, !strict, let latest, ClickEffect.isBlank(pixels, in: latest), NamedElements.inPage(picked.control) {
            throw VNCTransportError("what has that name is not visible; nothing was clicked")
        }
        let reasons = try NamesFirst.namedReasons(picked.query, texts: texts, lines: onScreen, on: pixels, refused: refused)
        guard let refused else { return [] }
        return reasons + [
            FocusGuard.reason("the control there reads", texts: texts, refused: refused),
            FocusGuard.dialogReason("the control there reads", control: texts,
                                    dialog: { dialogTexts(around: picked.element) }, refused: refused),
            pasteMenuReason(picked.control),
        ]
    }

    /// What the model calls a button says nothing of what it does: the whole line under the click is read.
    private static func lineReasons(at target: VNCBatchPoint) -> [String] {
        guard let refused else { return [] }
        var found: [String] = []
        for line in onScreen
        where (line.x - 4...line.x + line.w + 4).contains(target.x) && (line.y - 4...line.y + line.h + 4).contains(target.y)
        {
            // OCR reads a line a little differently from one picture to the next; what the control says of
            // itself does not, so the tag that binds a yes is made from that when there is any.
            let point = CGPoint(x: origin.x + Double(target.x) / scale, y: origin.y + Double(target.y) / scale)
            let said = controlTexts(at: point)
            if let reason = FocusGuard.reason("the text there reads", texts: [line.text], refused: refused,
                                              tagged: said.isEmpty ? nil : said) {
                found.append(reason)
            }
        }
        return found
    }

    // MARK: Guarding the keyboard

    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        if result == .cannotComplete { unansweredReads &+= 1 }
        guard result == .success else { return nil }
        return value
    }

    static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    static func role(_ element: AXUIElement) -> String? { attribute(element, kAXRoleAttribute) as? String }

    /// What an element says of itself. A text field's value is the user's own text, not a command.
    /// In a dialog a text role's value is read too: a read-only text area may hold the message.
    private static func texts(of element: AXUIElement, inDialog: Bool = false) -> [String] {
        FocusGuard.textAttributes(role: role(element), inDialog: inDialog).compactMap { attribute(element, $0) as? String }
    }

    /// The item highlighted in an open menu of the app's menu bar, submenus included.
    private static func highlightedMenuItem(in app: AXUIElement) -> AXUIElement? {
        let selected = { (item: AXUIElement) in attribute(item, kAXSelectedAttribute) as? Bool == true }
        // A context menu is a menu of the app's own, outside the menu bar.
        for menu in children(app) where role(menu) == "AXMenu" {
            if let item = children(menu).first(where: selected) { return item }
        }
        guard let bar = element(attribute(app, kAXMenuBarAttribute)) else { return nil }
        var open = children(bar).first(where: selected)
        var found: AXUIElement?
        for _ in 0..<8 {
            guard let title = open, let menu = children(title).first,
                let item = children(menu).first(where: selected)
            else { break }
            found = item
            open = item
        }
        return found
    }

    private static var woken: Set<pid_t> = []

    /// Chromium and Electron build their accessibility tree only when asked.
    static func wake(_ app: AXUIElement) {
        guard !woken.contains(expected) else { return }
        woken.insert(expected)
        AccessibilityWake.wake { name in
            AXUIElementSetAttributeValue(app, name as CFString, kCFBooleanTrue) == .success
        }
    }

    /// The default buttons of the focused window and its sheets, each as what it says of itself, with the text of
    /// the window or sheet it belongs to (nil when unreadable).
    private static func defaultButtons(in app: AXUIElement) -> [(texts: [String], owner: AXUIElement)] {
        guard let window = element(attribute(app, kAXFocusedWindowAttribute)) else { return [] }
        let sheets = children(window).filter { role($0) == "AXSheet" }
        return ([window] + sheets).compactMap { owner in
            element(attribute(owner, kAXDefaultButtonAttribute)).map { button in
                let said = texts(of: button)
                return (said, owner)
            }
        }
    }

    /// Every default button that would ask: its own risky word, or a generic one in a risky or unreadable dialog.
    private static func defaultButtonReasons(in app: AXUIElement, refused: NSRegularExpression) -> [String?] {
        let buttons = defaultButtons(in: app)
        let prefix = "Return would press the default button"
        return [FocusGuard.defaultButtonRefusal(buttons.map(\.texts), refused: refused)]
            + buttons.map { button in
                FocusGuard.dialogReason(prefix, control: button.texts, dialog: { dialogTexts(of: button.owner, fresh: true) },
                                        refused: refused)
            }
    }

    // MARK: The dialog around a generic button

    /// A slow or hung app must not stall a check: each accessibility call gives up after a moment, and a
    /// dialog read gives up after a wall-clock budget. Either reads as unreadable, which asks.
    private static var timeoutSet = false
    private static var unansweredReads = 0
    private static var accessibilityLimit: Float?
    static func limitAccessibility() {
        guard !timeoutSet else { return }
        timeoutSet = true
        accessibilityLimit = nil
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)
    }
    /// Shorter for a while; nil: as it was before. 0 is what macOS starts with.
    static func limitAccessibility(to seconds: Float?) {
        accessibilityLimit = seconds
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), seconds ?? (timeoutSet ? 1.0 : 0))
    }

    private static let readBudget: TimeInterval = 1.5
    private static var readDeadline = Date.distantFuture
    private static var expired: Bool { Date() > readDeadline }

    static func ancestors(of control: AXUIElement, limit: Int = 40) -> [AXUIElement]? {
        var found: [AXUIElement] = []
        var node = control
        while found.count < limit, let parent = element(attribute(node, kAXParentAttribute)) {
            if expired { return nil }
            found.append(parent)
            node = parent
        }
        return found
    }

    /// What an element and what is inside it say, a bounded number of elements within the budget.
    private static func walk(_ root: AXUIElement, limit: Int) -> (items: [FocusGuard.DialogItem], complete: Bool) {
        FocusGuard.walk(root, limit: limit, children: children, read: { node, inControl in
            FocusGuard.DialogItem(role: role(node), texts: texts(of: node, inDialog: true), inControl: inControl)
        }, expired: { expired })
    }

    static func frame(of node: AXUIElement) -> CGRect? {
        var point = CGPoint.zero
        var size = CGSize.zero
        guard let position = axValue(attribute(node, kAXPositionAttribute)),
            let extent = axValue(attribute(node, kAXSizeAttribute)),
            AXValueGetValue(position, .cgPoint, &point), AXValueGetValue(extent, .cgSize, &size)
        else { return nil }
        return CGRect(origin: point, size: size)
    }

    /// What a dialog says: accessibility and the OCR lines inside it together. Nil when unreadable: the walk
    /// was cut short, or nothing but its title and buttons reads.
    private static func dialogTexts(of dialog: AXUIElement, fresh: Bool = false) -> [String]? {
        limitAccessibility()
        if fresh { readDeadline = Date().addingTimeInterval(readBudget) }
        let (items, complete) = walk(dialog, limit: 300)
        var seen: [String] = []
        if let box = frame(of: dialog) {
            let rect = CGRect(x: (box.minX - origin.x) * scale, y: (box.minY - origin.y) * scale,
                              width: box.width * scale, height: box.height * scale)
            seen = FocusGuard.lines(onScreen, inside: rect)
        }
        let title = [attribute(dialog, kAXTitleAttribute) as? String].compactMap { $0 }
        return FocusGuard.dialogText(items: items, complete: complete && !expired, lines: seen, title: title)
    }

    /// The text of the dialog a control belongs to: see FocusGuard.dialogIndex for which ancestor that is.
    private static func dialogTexts(around control: AXUIElement?) -> [String]? {
        guard let control else { return nil }
        limitAccessibility()
        readDeadline = Date().addingTimeInterval(readBudget)
        defer { readDeadline = .distantFuture }
        guard let chain = ancestors(of: control) else { return nil }
        let kinds = chain.map { (role: role($0), subrole: attribute($0, kAXSubroleAttribute) as? String) }
        var cut = false
        let index = FocusGuard.dialogIndex(kinds) { at in
            let (items, complete) = walk(chain[at], limit: 60)
            if !complete { cut = true }
            return !FocusGuard.messages(items).isEmpty
        }
        // A group cut short may have hidden the message: fail closed rather than climb past it.
        let modal = index.map { kinds[$0].role == "AXSheet" || FocusGuard.dialogSubroles.contains(kinds[$0].subrole ?? "") }
        guard !cut || modal == true, !expired else { return nil }
        guard let index else { return nil }
        if let read = dialogTexts(of: chain[index]) { return read }
        // A web page too big to read whole, its modal no group of its own: what shows of the page instead.
        guard kinds[index].role == "AXWebArea" else { return nil }
        return pageOnScreen(chain[index], outer: Array(chain[(index + 1)...]))
    }

    /// Set when a web page needed reading from the screen and there was no picture yet: the check takes one.
    private static var wantsPicture = false

    /// The OCR lines in the visible part of a web area, as a dialog's text: nil when there is no picture or
    /// nothing but buttons reads there.
    private static func pageOnScreen(_ page: AXUIElement, outer: [AXUIElement]) -> [String]? {
        guard !onScreen.isEmpty else {
            wantsPicture = true
            return nil
        }
        guard let box = frame(of: page), let shown = FocusGuard.visible(box, within: outer.compactMap(frame(of:)))
        else { return nil }
        let rect = CGRect(x: (shown.minX - origin.x) * scale, y: (shown.minY - origin.y) * scale,
                          width: shown.width * scale, height: shown.height * scale)
        return FocusGuard.dialogText(items: [], complete: true, lines: FocusGuard.lines(onScreen, inside: rect))
    }

    /// Return in a true dialog that names no default button (Safari's confirm()): every button in it may be the
    /// one pressed, so a risky one, or a generic one in a risky or unreadable dialog, asks.
    private static func modalButtonReasons(around control: AXUIElement?, refused: NSRegularExpression) -> [String?] {
        guard let control else { return [] }
        limitAccessibility()
        readDeadline = Date().addingTimeInterval(readBudget)
        defer { readDeadline = .distantFuture }
        guard let chain = ancestors(of: control) else { return ["Return would press a button in a dialog that cannot be read"] }
        let kinds = chain.map { (role: role($0), subrole: attribute($0, kAXSubroleAttribute) as? String) }
        guard let index = FocusGuard.modalIndex(kinds) else { return [] }
        let (items, complete) = walk(chain[index], limit: 300)
        let buttons = FocusGuard.buttons(items)
        let prefix = "Return would press a button that reads"
        return [FocusGuard.defaultButtonRefusal(buttons, refused: refused)] + buttons.map { button in
            FocusGuard.dialogReason(prefix, control: button, dialog: {
                complete ? FocusGuard.dialogText(items: items, complete: !expired, lines: []) : nil
            }, refused: refused)
        }
    }

    /// With --refuse-text, before every key without Command or Control and every typed character. `enter`: the
    /// key is Return, which also presses the dialog's default button.
    /// `askable`: nothing of the step has been sent yet, so the agent may put a risky label to the user instead.
    private static func checkFocus(_ input: FocusGuard.Input, enter: Bool = false, activates: Bool = false,
                                   askable: Bool = true) throws {
        let (reasons, same) = try focusReasons(input, enter: enter, activates: activates,
                                               typing: input == .type, recheck: true)
        switch FocusGuard.verdict(reasons, allowed: allowedAsks, askable: askable, same: same) {
        case .proceed: return
        case .ask(let reason): throw AskFirst(reason)
        case .block(let reason):
            throw VNCTransportError("Blocked: \(reason). Do not try to get around this; tell the user.")
        }
    }

    private static func canClear(_ focused: AXUIElement?) -> Bool {
        guard let focused else { return false }
        var writable = DarwinBoolean(false)
        let editable = AXUIElementIsAttributeSettable(focused, kAXValueAttribute as CFString, &writable) == .success
            && writable.boolValue && (attribute(focused, kAXEnabledAttribute) as? Bool != false) // Notes omits AXEnabled.
        let names = fieldNames(focused)
        return !AgentPointer.namesSecret(names) && !FocusGuard.isTerminal(names) && FocusGuard.canClear(
            role: role(focused), editable: editable, password: isPassword(focused),
            bundle: NSRunningApplication(processIdentifier: expected)?.bundleIdentifier)
    }

    /// What has the keyboard: a never-allowed refusal throws; the reasons to ask are returned, with whether it is
    /// still the element checked first.
    private static func focusReasons(_ input: FocusGuard.Input, enter: Bool, activates: Bool = false,
                                     typing: Bool = false, recheck: Bool = false) throws
        -> (reasons: [String?], same: Bool)
    {
        guard let refused else { return ([], true) }
        let app = AXUIElementCreateApplication(expected)
        wake(app)
        limitAccessibility()
        let focused = highlightedMenuItem(in: app) ?? element(attribute(app, kAXFocusedUIElementAttribute))
        let identifier = focused.flatMap { attribute($0, kAXIdentifierAttribute) as? String }
        // A yes only waives the selection question, never the normal Delete refusals below.
        if clearText, input == .erase, !allowedAsks.contains(FocusGuard.clearReason), !canClear(focused) {
            throw AskFirst(FocusGuard.clearReason)
        }
        if let reason = FocusGuard.refusal(input, role: focused.flatMap(role), texts: focused.map { texts(of: $0) } ?? [],
                                           refused: refused, identifier: identifier, risky: false) {
            throw VNCTransportError("Blocked: \(reason). Do not try to get around this; tell the user.")
        }
        if !recheck { checkedFocus = focused }
        let same = focused.flatMap { now in checkedFocus.map { CFEqual(now, $0) } } ?? false
        var draft: [String?] = []
        if typing, let focused {
            guard same else { throw blocked("the typing field changed") }
            guard !isPassword(focused) else { throw blocked("a password field has the keyboard") }
            let names = fieldNames(focused)
            guard !FocusGuard.isTerminal(names) else { throw blocked("a terminal has the keyboard") }
            // Only before the first character: a field that completes names selects its own ending as one types.
            draft = FocusGuard.draftReasons(names: names, selected: recheck ? nil : selection(in: focused))
        }
        // A field labelled “Reply” is not a Reply button. Return still checks both it and the dialog.
        let reasons = draft + [
            typing && !enter ? nil : FocusGuard.reason("what has the keyboard reads", texts: focused.map { texts(of: $0) } ?? [], refused: refused),
        ] + (enter ? defaultButtonReasons(in: app, refused: refused) + modalButtonReasons(around: focused, refused: refused) : [])
            + [
            activates ? FocusGuard.dialogReason("what has the keyboard reads", control: focused.map { texts(of: $0) } ?? [],
                                                      dialog: { dialogTexts(around: focused) }, refused: refused) : nil,
            input == .press ? focused.flatMap(pasteMenuReason) : nil,
        ]
        return (reasons, same)
    }

    /// The user said yes to a button in a dialog, and this is the step it was for.
    private static var answered: Bool { opening && allowedAsks.contains(where: SystemDialog.isAsk) }

    /// Every check that can be made before anything of the step is sent, all of them run: a never-allowed refusal
    /// throws, and every reason to ask is returned, so the user is asked once about all of them. Sends nothing.
    private static func preInput(_ step: VNCBatchStep, to target: VNCBatchPoint?) async throws -> [String] {
        try checkFront()
        var reasons: [String?] = []
        switch step.action {
        case .click:
            guard let target else { break }
            recoveryClick = nil
            if let token = recoveryToken, case .click(.says(let words), let button, let count) = step.action,
               words.caseInsensitiveCompare("Delete") == .orderedSame, button == 1, count == 1,
               NSRunningApplication(processIdentifier: expected)?.bundleIdentifier == "com.apple.Notes",
               token == recoveryTarget(path: ["Delete"], words: recoveryWords) {
                recoveryClick = token
            }
            let point = CGPoint(x: origin.x + Double(target.x) / scale, y: origin.y + Double(target.y) / scale)
            try checkPartner(at: point)
            if case .click(.says(let words), _, _) = step.action, close == nil, SystemDialogs.root == nil,
                picturedMenus.isEmpty, Browsers.isKnown(NSRunningApplication(processIdentifier: expected)?.bundleIdentifier) {
                ordinaryPage = try NamedElements.checkPage(words, at: point, in: AXUIElementCreateApplication(expected),
                                                           display: display, refused: refused)
            }
            reasons += try namedReasons(at: point)
            reasons += try SystemDialogs.clickReasons(
                at: point, lines: linesAt(target), front: expected, agent: strict,
                answered: answered)
            guard let refused else { break }
            // The whole line at the point, also when the control was found by its name.
            reasons += lineReasons(at: target)
            reasons += controlReasons(at: point, target: target, refused: refused)
            let pick = try pickReason(at: point, target: target)
            // With its menu gone, a yes to an item must not go to whatever says the same now.
            guard pick != nil || !opening || !allowedAsks.contains(where: OpenMenu.isPick) else {
                throw VNCTransportError("the menu that was asked about is gone; nothing was clicked")
            }
            reasons.append(pick)
            // A yes to one of several alike is for the one that was there: were the page to move, it asks again.
            if step.number != nil, checkOnly || !allowedAsks.isEmpty || reasons.contains(where: { $0 != nil }) {
                reasons.append((arrived ?? place(at: point, target: target)).reason(at: point))
            }
            if recoveryClick != nil {
                for reason in reasons.compactMap({ $0 }) where recoveryWaivable(reason) && !allowedAsks.contains(reason) {
                    allowedAsks.append(reason)
                }
            }
        case .key(_, let keysyms):
            if strict, nativeMenu().open {
                guard OpenMenu.closes(keysyms) else { throw VNCTransportError(OpenMenu.noKeys) }
                return []
            }
            if !keysyms.contains(Keysyms.meta), !keysyms.contains(Keysyms.control) { try checkNoPassword() }
            if strict, let clip = ClipboardKey(keysyms) { reasons += try clipboardReasons(clip) }
            if !strict, ClipboardKey(keysyms) == .paste { try checkPasteTarget() }
            if FocusGuard.input(forKey: keysyms) != nil || keysyms.last == Keysyms.return {
                reasons += try SystemDialogs.keyReasons(
                    presses: [Keysyms.return, 0x20].contains(keysyms.last), front: expected, agent: strict,
                    answered: answered)
            }
            if let input = FocusGuard.input(forKey: keysyms) {
                let activates = FocusGuard.activates(keysyms)
                wantsPicture = false
                var found = try focusReasons(input, enter: keysyms.last == Keysyms.return, activates: activates).reasons
                // A big page is read from the screen: a picture only when one was needed, then checked again.
                if wantsPicture, CGPreflightScreenCaptureAccess(), let lines = try? await read(try await capture()) {
                    onScreen = lines
                    found = try focusReasons(input, enter: keysyms.last == Keysyms.return, activates: activates).reasons
                }
                reasons += found
            }
        case .type(_, let runs):
            let characters = runs.flatMap { run -> [String] in
                switch run {
                case .keys(let keysyms): return keysyms.map(text(of:))
                case .paste(let text): return text.map(String.init)
                }
            }
            guard !characters.isEmpty else { break }
            guard !strict || !nativeMenu().open else { throw VNCTransportError(OpenMenu.noKeys) }
            try checkNoPassword()
            reasons += try SystemDialogs.keyReasons(
                presses: characters.contains("\n") || characters.contains(" "), front: expected, agent: strict,
                    answered: answered)
            // A Return anywhere in the text presses the default button: asked now, not halfway through.
            if characters.contains("\t") { reasons.append("a tab may change focus or submit") }
            reasons += try focusReasons(.type, enter: characters.contains("\n"), typing: true).reasons
        default: break
        }
        return FocusGuard.unwaived(reasons, allowed: [])
    }

    /// The agent's copy, cut or paste: never in a password field, a cut or a paste only in a text field that is not
    /// the address field, and a paste of a clipboard marked secret only after a yes to just that.
    static func clipboardReasons(_ clip: ClipboardKey) throws -> [String?] {
        try checkNoPassword()
        let focused = element(attribute(AXUIElementCreateApplication(expected), kAXFocusedUIElementAttribute))
        if focused.map(isPassword) == true {
            throw VNCTransportError("a password field has the keyboard; wrangle does not copy or paste there")
        }
        guard clip != .copy else { return [] }
        let reasons = try focusReasons(.type, enter: false).reasons
        guard clip == .paste else { return reasons }
        let board = NSPasteboard.general
        return reasons + [ClipboardKey.secretReason((board.types ?? []).map(\.rawValue), change: board.changeCount)]
    }

    /// A plain paste never goes into a password field either.
    static func checkPasteTarget() throws {
        try checkNoPassword()
        let focused = element(attribute(AXUIElementCreateApplication(expected), kAXFocusedUIElementAttribute))
        if focused.map(isPassword) == true {
            throw VNCTransportError("a password field has the keyboard; wrangle does not paste there")
        }
    }

    static func isPassword(_ field: AXUIElement) -> Bool {
        attribute(field, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole
    }

    /// A copy that copied nothing stops here: a paste after it would paste whatever was on the clipboard before.
    /// Only the clipboard's count of changes is read.
    private static func copied(since change: Int) async throws {
        let deadline = Date().addingTimeInterval(1.5)
        while NSPasteboard.general.changeCount == change {
            guard Date() < deadline else {
                throw VNCTransportError("nothing was copied: no text is selected, or the app does not copy it")
            }
            try await pause(0.03)
        }
    }

    /// Asks once about every reason not already said yes to.
    static func askAll(_ reasons: [String]) throws {
        let open = FocusGuard.unwaived(reasons, allowed: allowedAsks)
        guard !open.isEmpty else { return }
        if let sounded = NamedElements.sounded {
            throw VNCTransportError("“\(FocusGuard.quoteLine(sounded.name))” only sounds like what was said, and needs your yes; say its name")
        }
        // A yes to a plain request runs it again, so a step already sent would be sent twice.
        guard opening else { throw VNCTransportError("\(open[0]), which needs your yes; ask for that step by itself") }
        throw AskFirst(open)
    }

    /// What had the keyboard at the step's first check: a yes holds mid-type only while it still does.
    private static var checkedFocus: AXUIElement?

    /// What the element under a point says of itself, and its control's when it sits inside one.
    static func hitElement(at point: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
        return hit
    }

    private static func controlTexts(at point: CGPoint) -> [String] {
        controlTexts(of: hitElement(at: point))
    }

    private static func controlTexts(of hit: AXUIElement?) -> [String] {
        guard let hit else { return [] }
        var said = texts(of: hit)
        let controls: Set<String> = ["AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton",
                                     "AXCheckBox", "AXRadioButton", "AXMenuBarItem"]
        if let parent = element(attribute(hit, kAXParentAttribute)), controls.contains(role(parent) ?? "") {
            said += texts(of: parent)
        }
        return said
    }

    /// Right before the button goes down: the page may have put another control under the pointer.
    /// `askable`: no click of this step was sent yet. A risk found on a later click of a double click blocks:
    /// a yes would rerun the step and click again.
    private static func checkControl(at point: CGPoint, askable: Bool) throws {
        let named = try namedReasons(at: point)
        guard let refused else { return }
        let target = VNCBatchPoint(x: Int((point.x - origin.x) * scale), y: Int((point.y - origin.y) * scale))
        let found = named + controlReasons(at: point, target: target, refused: refused) + [try pickReason(at: point, target: target)]
        switch FocusGuard.verdict(found, allowed: allowedAsks, askable: askable) {
        case .proceed:
            if let token = recoveryClick, token != recoveryTarget(path: ["Delete"], words: recoveryWords) {
                throw VNCTransportError("the selection changed; nothing was clicked")
            }
            return
        case .ask(let reason): throw AskFirst(reason)
        case .block(let reason):
            throw VNCTransportError("Blocked: \(reason). Do not try to get around this; tell the user.")
        }
    }

    /// The control under a point: its own risky word, and for a generic one (by accessibility, or by the OCR line
    /// there when accessibility reads nothing) the dialog around it.
    private static func controlReasons(at point: CGPoint, target: VNCBatchPoint, refused: NSRegularExpression)
        -> [String?]
    {
        limitAccessibility()
        let hit = hitElement(at: point)
        var said = controlTexts(at: point)
        // A word inside a link or button that says more: the press is for all of "Delete Billing details".
        var whole = true
        if let hit, !FocusGuard.controlRoles.contains(role(hit) ?? "") {
            let around = enclosing(hit, in: ["AXLink", "AXButton"], levels: 12, limit: 200)
            said += around.labels
            whole = around.complete
        }
        let control = FocusGuard.controlWords(said: said, lines: linesAt(target))
        let menuItem = hit.flatMap { hit in
            [hit] + [element(attribute(hit, kAXParentAttribute))].compactMap { $0 }
        }?.first { role($0) == "AXMenuItem" }
        return [
            FocusGuard.reason("the control there reads", texts: said, refused: refused),
            whole ? nil : "the control there cannot be read whole",
            FocusGuard.dialogReason("the control there reads", control: control,
                                    dialog: { dialogTexts(around: hit) }, refused: refused),
            menuItem.flatMap(pasteMenuReason),
        ]
    }

    static func refuses(_ texts: [String]) -> Bool { refused.map { FocusGuard.risky(texts, refused: $0) != nil } ?? true }

    /// The ordinary risk reason for a Delete click alone, which a valid recoverable note selection waives.
    private static func recoveryWaivable(_ reason: String) -> Bool {
        let lower = reason.lowercased()
        guard lower.contains("\"delete\"") else { return false }
        return !lower.replacingOccurrences(of: "\"delete\"", with: "").contains("\"")
    }

    /// For a press of the agent's on the control in `box`: all that is checked before a click of its, by the text of the
    /// screen level with the control. A reason to ask leaves it to the mouse way, which asks; what is refused throws, as
    /// there. Reading took a moment, so the screen must still look the same there. Returns the check for right before.
    static func checkAround(_ box: CGRect, _ step: VNCBatchStep, toolbar: AXUIElement? = nil,
                            live: Bool = false) async throws -> () throws -> Void {
        let picture = try await capture()
        guard display.contains(box), let area = PressRules.surroundings(
            of: box.offsetBy(dx: -origin.x, dy: -origin.y), scale: scale, width: picture.width, height: picture.height)
        else { throw PressDecline.noPicture }
        var known = picture.cropped(to: area)
        // Text that cannot be read is no refusal: the mouse way reads it anew.
        func read(_ strip: Framebuffer) async throws -> [OCRLine] {
            do { return try await WrangleVNC.recognizeText(strip) } catch { throw PressDecline.noPicture }
        }
        let lines = try await read(known)
        onScreen = lines.map { line in
            var line = line
            line.y += area.y
            return line
        }
        let point = CGPoint(x: box.midX, y: box.midY)
        let target = VNCBatchPoint(x: Int((point.x - origin.x) * scale), y: Int((point.y - origin.y) * scale))
        // A button that approves something is judged by all its dialog says, and here only a strip of it was read.
        guard !FocusGuard.isGeneric(linesAt(target)) else { throw PressDecline.asks }
        // The words may be drawn somewhere else, with this only called so.
        let inside = box.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: -2, dy: -2)
        guard case .click(.says(let words), _, _) = step.action, VNCSays.places(query: words, in: onScreen).contains(where: {
            inside.contains(CGPoint(x: (Double($0.x) + Double($0.w) / 2) / scale, y: (Double($0.y) + Double($0.h) / 2) / scale))
        }) || (toolbar != nil && VNCSays.places(query: words, in: onScreen).isEmpty) else { throw PressDecline.notWritten }
        guard try await preInput(step, to: target).isEmpty else { throw PressDecline.asks }
        // A cursor that blinks level with it is no other text: read again, twice and no more.
        // A live row and its neighbours change their status by themselves; the row itself is read
        // again and checked after this, so only the checks above apply to its changing strip.
        if !live {
            for last in [false, true] {
                let now = try await keepPictureBounds ? capture(only: wholeScreen).cropped(to: area) : capture(only: area)
                if ClickEffect.alike(known, now) { break }
                guard !last, try await read(now).map(\.text) == lines.map(\.text) else { throw PressDecline.changed }
                known = now
            }
        }
        return {
            try checkControl(at: point, askable: true)
            if let toolbar {
                guard let hit = hitElement(at: point), CFEqual(hit, toolbar), frame(of: toolbar) == box,
                      attribute(toolbar, kAXEnabledAttribute) as? Bool == true else { throw PressDecline.changed }
            }
        }
    }

    // MARK: Open menus

    private static func blocked(_ reason: String) -> VNCTransportError {
        VNCTransportError("Blocked: \(reason). Do not try to get around this; tell the user.")
    }

    /// The windows of the app in front that float where menus do.
    static func menuWindows(in stack: [[String: Any]]? = nil) -> [(number: Int, box: CGRect)] {
        (stack ?? windows()).filter {
            $0[kCGWindowOwnerPID as String] as? pid_t == expected && $0[kCGWindowLayer as String] as? Int == OpenMenu.layer
        }.map { ($0[kCGWindowNumber as String] as? Int ?? 0, bounds(of: $0)) }
    }

    /// What a click of the agent's would pick, when it lands in an open menu: see OpenMenu.
    private static func pickReason(at point: CGPoint, target: VNCBatchPoint) throws -> String? {
        guard strict else { return nil }
        limitAccessibility()
        let current = menuWindows().first { $0.box.contains(point) }
        let window = current?.number
        if !picturedMenus.isEmpty {
            guard let current, let was = picturedMenus.first(where: { $0.box.contains(point) }), was == current else { throw changed }
        }
        var hit = hitElement(at: point)
        // A menu that has just opened may not answer at once.
        for _ in 0..<3 where hit == nil && window != nil {
            usleep(50_000)
            hit = hitElement(at: point)
        }
        // Far up, as only the web area tells a page's menu from a native one.
        let chain = hit.flatMap { hit in ancestors(of: hit, limit: 200).map { [hit] + $0 } }?.map { node in
            let role = role(node)
            guard role == "AXMenuItem" else { return OpenMenu.Node(role) }
            let names = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { attribute(node, $0) as? String }
            return OpenMenu.Node(role, name: FocusGuard.nonBlank(names).first,
                                 enabled: attribute(node, kAXEnabledAttribute) as? Bool ?? false)
        }
        if !picturedMenus.isEmpty, chain?.contains(where: { $0.role == "AXMenu" }) != true { throw changed }
        let finder = NSRunningApplication(processIdentifier: expected)?.bundleIdentifier == "com.apple.finder"
        switch OpenMenu.answer(chain: chain, window: window, lines: linesAt(target), after: afterRightClick,
                               said: afterRightClick ? controlTexts(at: point) : [], finder: finder) {
        case .none: return nil
        case .ask(let reason): return reason
        case .refuse(let reason): throw blocked(reason)
        }
    }

    /// Whether a native menu of the app in front is open, and the outermost one. One that cannot be read counts as
    /// open; a window that floats as high and holds something else, such as a list that completes what is typed, does not.
    static func nativeMenu() -> (open: Bool, root: AXUIElement?) {
        var open = false
        limitAccessibility()
        for (_, box) in menuWindows() {
            var other = false
            for share in [0.5, 0.2, 0.8] {
                var pid: pid_t = 0
                guard let hit = hitElement(at: CGPoint(x: box.midX, y: box.minY + box.height * share)),
                    AXUIElementGetPid(hit, &pid) == .success, pid == expected, let above = ancestors(of: hit)
                else { continue }
                if let root = ([hit] + above).last(where: { role($0) == "AXMenu" }) { return (true, root) }
                other = true
            }
            if !other { open = true }
        }
        return (open, nil)
    }

    /// Whether the mouse rests on an item of a native menu that has a submenu, and that is open. macOS opens it for the
    /// mouse alone, a moment after it comes: a click adds nothing, and what comes up beside the item looks like another row.
    private static func submenuOpened(at point: CGPoint) async throws -> Bool {
        limitAccessibility()
        guard let under = menuWindows().first(where: { $0.box.contains(point) }), let hit = hitElement(at: point),
            role(hit) == "AXMenuItem", let submenu = children(hit).first(where: { role($0) == "AXMenu" })
        else { return false }
        let deadline = Date().addingTimeInterval(1)
        while true {
            if let box = frame(of: submenu), OpenMenu.shows(box, beside: under.number, windows: menuWindows()) { return true }
            guard Date() < deadline else { return false }
            try await pause(0.05)
        }
    }

    /// Asks the menu itself to close. No key is sent: Wrangle Voice holds Escape as its stop while the agent works.
    private static func closeMenu(_ root: AXUIElement?) async throws {
        precondition(!checkOnly, "--check-only never sends")
        guard let root else { throw VNCTransportError("the open menu cannot be read, so it is not closed; tell the user") }
        try checkSiteBeforeInput()
        // An app busy with its menu may answer late or not at all: whether the menu goes is what counts.
        AXUIElementPerformAction(root, kAXCancelAction as CFString)
        markInputSent()
        let deadline = Date().addingTimeInterval(1)
        while nativeMenu().open {
            guard Date() < deadline else { throw VNCTransportError("the open menu did not close; tell the user") }
            try await pause(0.05)
        }
        remark = "the menu is closed"
    }

    /// A menu item that pastes or auto-fills (by title, or a Command-V shortcut) asks.
    static func pasteMenuReason(_ item: AXUIElement) -> String? {
        FocusGuard.pasteMenuReason(role: role(item), title: attribute(item, kAXTitleAttribute) as? String,
                                   commandChar: attribute(item, kAXMenuItemCmdCharAttribute) as? String,
                                   modifiers: (attribute(item, kAXMenuItemCmdModifiersAttribute) as? NSNumber)?.intValue)
    }

    private static func linesAt(_ target: VNCBatchPoint) -> [String] {
        onScreen.filter {
            (($0.x - 4)...($0.x + $0.w + 4)).contains(target.x) && (($0.y - 4)...($0.y + $0.h + 4)).contains(target.y)
        }.map(\.text)
    }

    /// Put to the user unless they already said yes to exactly this reason for this step.
    private static func askFirst(_ reason: String?, askable: Bool = true) throws {
        switch FocusGuard.verdict([reason], allowed: allowedAsks, askable: askable) {
        case .proceed: return
        case .ask(let reason): throw AskFirst(reason)
        case .block(let reason):
            throw VNCTransportError("Blocked: \(reason). Do not try to get around this; tell the user.")
        }
    }

    private static var held = HeldInput()
    private static var terminations: [DispatchSourceSignal] = []

    /// pi stops a tool with TERM, a person at a terminal with INT, which may come between a key's down and up: let go of
    /// everything, put the mouse back, then leave.
    private static func letGoOnTerm() {
        terminations = [SIGTERM, SIGINT].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { () -> Void in letGo(number) } }
            source.resume()
            return source
        }
    }

    private static func letGo(_ number: Int32) -> Never {
        for code in held.releases { post(code, down: false, flags: []) }
        if let button = held.button, let point = CGEvent(source: nil)?.location {
            post(CGEvent(mouseEventSource: nil, mouseType: button == 1 ? .rightMouseUp : .leftMouseUp,
                         mouseCursorPosition: point, mouseButton: button == 1 ? .right : .left))
            // Before the mouse goes back, or this would be a drag.
            usleep(30_000)
        }
        mouse.end()
        // Wrangle Voice kills what is still there 2 s after it asked.
        ScreenPicture.finish(within: 1)
        exit(128 + number)
    }

    static func checkFront() throws {
        try checkUnlocked()
        let now = frontmost()
        if now == 0 || now != expected { throw Moved(to: now) }
    }

    /// The host of the page in the front browser window, with the same time limits as --front-site.
    static func readFrontSite(pid: pid_t) -> String {
        guard pid != 0, Browsers.canReadSite(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier) else { return "" }
        let previous = accessibilityLimit
        limitAccessibility(to: 0.2)
        defer { limitAccessibility(to: previous) }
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
        return FrontSite.host(of: address)
    }

    static func markInputSent() { inputSent = true }
    static func startStep() { inputSent = false }

    /// Tell the site once, at the start of the step, before anything is looked at or pressed.
    private static func tellSiteAtStart() {
        guard tellSite, !siteTold else { return }
        let host = readFrontSite(pid: frontmost())
        print("site \(host)")
        fflush(stdout)
        siteTold = true
    }

    /// With --require-site, before the final checks of a press or key: refuse a page that moved to another host.
    static func checkSiteBeforeInput() throws {
        guard let required = requireSite else { return }
        let host = readFrontSite(pid: frontmost())
        if let why = FrontSite.refusal(required: required, host: host, sent: inputSent) {
            throw VNCTransportError(why)
        }
    }

    /// Characters and Return do not go into a password field; a shortcut such as cmd+tab types nothing there.
    static func checkNoPassword() throws {
        guard !IsSecureEventInputEnabled() else {
            throw VNCTransportError("a password field has the keyboard; wrangle does not type there")
        }
    }

    /// These are meant to leave the app. After anything else, a new app in front is one that barged in.

    private static func send(_ step: VNCBatchStep, to target: VNCBatchPoint?) async throws {
        precondition(!checkOnly, "--check-only never sends")
        inputSent = false
        ordinaryPage = false
        NamedElements.pageCheck = nil
        defer { NamedElements.pageCheck = nil; NamedElements.firstPage = nil }
        oncePicture = nil
        defer { NamedElements.picked = nil; oncePicture = nil; intendedLink = nil; linkChanged = false }
        // Waited for here, so that nothing comes between the last check and the key.
        await overlayStarted()
        lap("overlay")
        let reasons = try await preInput(step, to: target)
        if preparing, reasons != allowedAsks { throw changed }
        try askAll(reasons)
        lap("checks")
        if strict, case .key(_, let keysyms) = step.action, OpenMenu.closes(keysyms) {
            let menu = nativeMenu()
            if menu.open { return try await closeMenu(menu.root) }
        }
        switch step.action {
        case .key(_, let keysyms):
            pointer.keys(AgentPointer.caption(key: keysyms, secret: AgentPointer.types(keysyms) && secretFocus()))
        case .type(_, let runs):
            let typed = runs.map { run -> String in
                switch run {
                case .keys(let keysyms): return keysyms.map(text(of:)).joined()
                case .paste(let text): return text
                }
            }
            pointer.keys(AgentPointer.caption(typed: typed.joined(), secret: secretFocus()))
        default: break
        }
        if case .key(_, _) = step.action { try checkSiteBeforeInput() }
        try checkFront()
        switch step.action {
        case .key(let combo, let keysyms):
            if !keysyms.contains(Keysyms.meta), !keysyms.contains(Keysyms.control) { try checkNoPassword() }
            if let input = FocusGuard.input(forKey: keysyms) {
                try checkFocus(input, enter: keysyms.last == Keysyms.return, activates: FocusGuard.activates(keysyms))
            }
            try verifyTerminalInput()
            let copies = [.copy, .cut].contains(ClipboardKey(keysyms))
            let change = NSPasteboard.general.changeCount
            try press(keysyms, combo: combo)
            if copies { try await copied(since: change) }
            if FocusGuard.rereadsFront(strict: strict, keysyms: keysyms) {
                try await pause(0.4)
                expected = frontmost()
            }
        case .type(let text, let runs):
            try verifyTerminalInput()
            let field = pinned ? checkedFocus : nil
            let before = field.flatMap { isPassword($0) ? nil : attribute($0, kAXValueAttribute) as? String }
            if step.bracket {
                try pasteBracket(text)
            } else {
                for (number, run) in runs.enumerated() {
                    switch run {
                    case .keys(let keysyms): try await type(keysyms.map(text(of:)), first: number == 0)
                    case .paste(let text): try await type(text.map(String.init), first: number == 0)
                    }
                }
            }
            if let field, let before, before.utf16.count < 100_000, frontmost() == expected,
               let now = element(attribute(AXUIElementCreateApplication(expected), kAXFocusedUIElementAttribute)),
               CFEqual(now, field), !isPassword(now), attribute(now, kAXValueAttribute) as? String == before + text {
                observedStep = "type"
            }
        case .click(_, let button, let count):
            guard let target else { return }
            let point = CGPoint(x: origin.x + Double(target.x) / scale, y: origin.y + Double(target.y) / scale)
            let query: String? = if case .click(.says(let text), _, _) = step.action, NamedElements.picked == nil { text } else { nil }
            if strict, !preparing, !answered, allowedAsks.isEmpty, reasons.isEmpty, onlyClick, !afterRightClick,
               step.number == nil, step.expect == nil, button == 1, count == 1, case .click(.says(let words), _, _) = step.action,
               try await pressAgentRow(words, step: step, point: point, target: target) { return }
            // Only Notes needs it so far: elsewhere an icon's inner picture may answer for the button, which the mouse accepts.
            if !preparing, keepPictureBounds, onlyClick, !afterRightClick, allowedAsks.isEmpty, SystemDialogs.shown == nil,
               picturedMenus.isEmpty, let picked = NamedElements.picked {
                do {
                    switch try await pressToolbar(picked, step: step) {
                    case .pressed(let note, _): remark = note; lap("toolbar press"); return
                    case .turnedOff, .mouse(.changed), .mouse(.covered): throw changed
                    case .mouse(let why): lap("not a toolbar press: \(why.rawValue)")
                    }
                } catch is PressDecline { throw changed }
            }
            showingTarget = false
            if strict { isDown = false }
            defer { if showingTarget && !isDown { pointer.rest() } }
            let eligible = LookOnce.eligible(careful: carefulClicks, answered: preparing || answered || !allowedAsks.isEmpty,
                menu: afterRightClick || !picturedMenus.isEmpty, dialog: SystemDialogs.shown != nil,
                button: Int(button), count: Int(count), named: query != nil || NamedElements.picked != nil)
            func prepare(once: Bool) async throws -> () async throws -> Bool {
                try await glide(to: point, saying: query, numbered: step.number != nil, agent: strict && count == 1, once: once) {
                    if preparing { NamedElements.pageCheck = nil }
                    let reasons = try await preInput(step, to: target)
                    if preparing, reasons != allowedAsks { throw changed }
                    try askAll(reasons)
                }
            }
            var sure = try await prepare(once: eligible && step.expect == nil)
            if oncePicture == nil, button != 4, try await submenuOpened(at: point) {
                showingTarget = false
                remark = "its submenu is open"
                return
            }
            // With `expect` the step already says what must follow.
            guard step.expect == nil else { return try await click(at: point, right: button == 4, count: count, sure: sure) }
            let shown = windowNumbers()
            lap("submenu")
            let ignoringTop = Int(NSStatusBar.system.thickness * 2 * scale)
            // The app's picture leaves out other apps, and the panels macOS shows on its behalf.
            let elsewhere = { frontmost() != expected || windowNumbers() != shown }
            var effect: Bool?
            if let baseline = oncePicture {
                do {
                    effect = try await ClickEffect.watchOnce(before: baseline, x: target.x, y: target.y, scale: max(1, Int(scale)),
                        ignoringTop: ignoringTop, look: { try await capture() }, click: {
                            try await click(at: point, right: false, count: 1, arrived: true, sure: sure)
                            lap("click")
                        }, elsewhere: elsewhere)
                } catch is OldPicture {
                    // Thrown only by the final hit, before any mouse event.
                    lap("stale hit")
                    oncePicture = nil
                    intendedLink = nil
                    sure = try await prepare(once: false)
                    if try await submenuOpened(at: point) { remark = "its submenu is open"; return }
                }
            }
            if oncePicture == nil, (strict || localQuestion || (webClick && button != 4)), count == 1, hovered != nil {
                // The picture taken right before the button also tells whether the page stood still.
                effect = try await ClickEffect.watchFromLastLook(
                    x: target.x, y: target.y, scale: max(1, Int(scale)), ignoringTop: ignoringTop,
                    look: { try await capture() },
                    click: {
                        lastLook = nil
                        try await click(at: point, right: button == 4, count: 1, arrived: true, sure: sure)
                        lap("click")
                        return lastLook
                    },
                    elsewhere: elsewhere)
                lastLook = nil
            } else if oncePicture == nil {
                effect = try await ClickEffect.watch(
                    x: target.x, y: target.y, scale: max(1, Int(scale)), ignoringTop: ignoringTop, first: hovered,
                    look: { try await capture() },
                    click: {
                        lap("steady")
                        try await click(at: point, right: button == 4, count: count, sure: sure)
                        lap("click")
                    },
                    elsewhere: elsewhere)
            }
            if agentClick, let intendedLink, let before = intendedLink.before, before != intendedLink.address {
                let deadline = Date().addingTimeInterval(0.4)
                let previous = accessibilityLimit
                limitAccessibility(to: 0.008)
                defer { limitAccessibility(to: previous) }
                while Date() < deadline, frontmost() == expected,
                    let window = element(attribute(AXUIElementCreateApplication(expected), kAXFocusedWindowAttribute)),
                    let original = onceWindow, CFEqual(window, original.window) {
                    let after = address(in: window, until: deadline)
                    if LookOnce.reached(intendedLink.address, before: before, after: after) {
                        effect = true
                        break
                    }
                    if deadline.timeIntervalSinceNow < 0.04 { break }
                    try await pause(0.04)
                }
            }
            if agentClick && count == 1 { singleClickEffect = effect }
            lap("effect")
            if effect == false { remark = VNCBatchReport.nothingChanged }
            if linkChanged, let intendedLink, frontmost() == expected,
                let window = element(attribute(AXUIElementCreateApplication(expected), kAXFocusedWindowAttribute)),
                let host = LookOnce.changedHost(intended: intendedLink.address, before: intendedLink.before,
                                                after: address(in: window).flatMap(URL.init(string:))) {
                remark = "the link changed when the mouse arrived; it led to \(host). Say “go back” to return"
                return
            }
            // A redirect alone proves nothing. A different link with focus at the
            // landing point while the original link is still there is stronger evidence.
            if let intendedLink, frontmost() == expected,
                let focused = element(attribute(AXUIElementCreateApplication(expected), kAXFocusedUIElementAttribute)),
                role(focused) == "AXLink", frame(of: focused)?.contains(point) == true,
                let destination = attribute(focused, kAXURLAttribute) as? URL, destination != intendedLink.address,
                attribute(intendedLink.element, kAXURLAttribute) as? URL == intendedLink.address {
                remark = "a different link has focus there; the click may have landed elsewhere. Say “go back” to return"
            }
        default:
            throw VNCUsageError(usage)
        }
    }

    // MARK: Showing the user

    static let pointer = AgentPointer(environment: ProcessInfo.processInfo.environment)
    private static let mouse = Mouse(pointer)
    private static var waitedForOverlay = false

    /// Gives an overlay started for this request a moment to come up, once.
    private static func overlayStarted() async {
        guard !waitedForOverlay else { return }
        waitedForOverlay = true
        let deadline = Date().addingTimeInterval(pointer.patience)
        while !pointer.ready, Date() < deadline { try? await pause(0.02) }
    }

    static let changed = VNCTransportError("what is under the pointer changed; nothing was clicked")

    /// An agent may use the row's default action only at the point already approved by every
    /// ordinary input check. No relocation, prepared approval or inherited answer here.
    private static func pressAgentRow(_ query: String, step: VNCBatchStep, point: CGPoint, target: VNCBatchPoint) async throws -> Bool {
        guard let hit = hitElement(at: point), let refused,
              ["AXButton", "AXGenericElement", "AXStaticText"].contains(role(hit)),
              let initial = NamedElements.read(hit, query: query), initial.node.liveTitle(query, refused: refused),
              let window = clickWindow(), SystemDialogs.shown == nil, picturedMenus.isEmpty, menuWindows().isEmpty,
              !NamedElements.inPage(hit), !passwordFocused(), !SystemDialogs.passwordPrompt(front: expected),
              !Browsers.isKnown(NSRunningApplication(processIdentifier: expected)?.bundleIdentifier) else { return false }
        let (tree, elements) = NamedElements.walk([window.window], display: display, query: query)
        guard let row = tree.liveRow(query, refused: refused), CFEqual(elements[row.index], hit),
              let box = tree.nodes[row.index].shown, box.contains(point),
              LookOnce.harmless(tree.texts(of: row.index), address: nil, refused: refused, surrounding: linesAt(target)) else { return false }
        onScreen = try await read(capture())
        try askAll(try await preInput(step, to: target))
        try checkSiteBeforeInput()
        try checkFront()
        guard let now = clickWindow(), CFEqual(now.window, window.window), now.bounds == window.bounds,
              now.cursor == window.cursor, !MacCursor.pressed, !mouse.isTheUsers,
              menuWindows().isEmpty, SystemDialogs.find(front: expected) == nil, !passwordFocused(),
              let final = hitElement(at: point), CFEqual(final, hit),
              attribute(final, kAXEnabledAttribute) as? Bool == true,
              let current = NamedElements.read(final, query: query), current.children.isEmpty,
              current.node.role == initial.node.role, current.node.frame == box, current.node.liveTitle(query, refused: refused),
              LookOnce.harmless([query], address: nil, refused: refused, surrounding: linesAt(target)) else { throw changed }
        pointer.press(at: point)
        isDown = true
        markInputSent()
        if AXUIElementPerformAction(final, kAXPressAction as CFString) != .success { remark = VNCBatchReport.nothingChanged }
        return true
    }

    /// What the click was found on, while a step is checked again with the mouse over it. A yes to one of several
    /// alike was for that: a hover must not make it another question.
    private static var arrived: ClickPlace?

    /// A title and a separate preview can be two links to the same destination. Never infer a
    /// preview from an image role or a name: Safari exposes the playing video as a blob-backed
    /// empty group. The video must be clear of both the title and its matched ink.
    private static func link(around hit: AXUIElement, heading: Bool) -> URL? {
        var current = hit
        for _ in 0..<6 {
            guard let parent = element(attribute(current, kAXParentAttribute)) else { return nil }
            if role(current) == "AXLink" {
                guard !heading || role(parent) == "AXHeading" else { return nil }
                return attribute(current, kAXURLAttribute) as? URL
            }
            current = parent
        }
        return nil
    }

    /// The frame of a video element there that belongs to the same link, clear of the title. Whether it plays is not known.
    private static func playing(at point: CGPoint, beside title: CGRect, url: URL) -> CGRect? {
        guard let hit = hitElement(at: point), role(hit) == "AXGroup",
            attribute(hit, kAXSubroleAttribute) as? String == "AXEmptyGroup",
            (attribute(hit, kAXURLAttribute) as? URL)?.scheme == "blob", let video = frame(of: hit),
            !video.intersects(title), video.contains(point), link(around: hit, heading: false) == url else { return nil }
        return video
    }

    /// For the agent the hidden mouse settles while the blue pointer travels. The page may change on the way, or while its picture was
    /// being read: then nothing is clicked. What is there is compared before the mouse comes. With the mouse there,
    /// which may light it up or lift it, it is recorded anew: the words must still be there in a new picture, it must
    /// be the same thing as at first, and every check made before is made again. Returns the check to make once more
    /// right before the button goes down: false when it took the time to read, and all others are due again.
    @discardableResult
    private static func glide(to point: CGPoint, saying query: String? = nil, numbered: Bool = false, agent: Bool = false,
                              once: Bool = false, recheck: () async throws -> Void) async throws -> () async throws -> Bool {
        precondition(!checkOnly, "--check-only never sends")
        let target = VNCBatchPoint(x: Int((point.x - origin.x) * scale), y: Int((point.y - origin.y) * scale))
        limitAccessibility()
        let was = onScreen
        let previousPicture = latest
        var named = close
        let under = hitElement(at: point)
        let before = place(hit: under, target: target)
        // Pin the URL independently of the frame: bold and lifted links may resize.
        // A failed first strip read can also take a plain web click through full OCR.
        func directLink(_ hit: AXUIElement?) -> AXUIElement? {
            guard let hit else { return nil }
            switch role(hit) {
            case "AXLink": return hit
            case "AXStaticText":
                guard let parent = element(attribute(hit, kAXParentAttribute)), role(parent) == "AXLink" else { return nil }
                return parent
            default: return nil
            }
        }
        let control = webClick && !strict ? directLink(under) : nil
        let pin = control.flatMap { attribute($0, kAXURLAttribute) as? URL }.map(LinkHover.Pin.init)
        // A mismatch must stop the click, not send it through whole-screen OCR again.
        do {
            let current = pin == nil && close?.numberAddress != nil
                ? NamedElements.picked.flatMap { attribute($0.control, kAXURLAttribute) as? URL } : nil
            named?.numberAddress = try LinkHover.numberAddress(first: close?.numberAddress, pin: pin, current: current)
        } catch { throw changed }
        let pinned = NamedElements.picked
        if let pin, let control, let pinned, CFEqual(control, pinned.control),
            named?.wordless == false, named?.requiresWhole == false,
            frame(of: control) == pinned.target?.box, LinkHover.safe(before.said, address: pin.address, strict: strict) {
            named?.link = pin
        }
        let browser = query != nil && picturedMenus.isEmpty && SystemDialogs.shown == nil
            && Browsers.isKnown(NSRunningApplication(processIdentifier: expected)?.bundleIdentifier)
        func checkHit(_ place: ClickPlace, hit: AXUIElement?) throws {
            // Only an agent's run: the user's own words for a link whose name differs from what it shows still click it.
            guard strict, browser, let query else { return }
            let refusal = VNCTransportError("cannot verify what receives the click over those words; nothing was clicked")
            guard let hit else { throw refusal }
            var direct = place
            direct.said = Self.texts(of: hit) // controlTexts can include a different control's name.
            let placeholder = attribute(hit, kAXPlaceholderValueAttribute) as? String
            guard direct.reachesWebText(query, placeholder: placeholder, enclosing: { enclosingLabels(hit) }) else { throw refusal }
        }
        try checkHit(before, hit: under)
        // Notes gives a folder's caption as a text field, but names the outline
        // cell containing it. Compare that same cell again at the last hit.
        let notes = once && NSRunningApplication(processIdentifier: expected)?.bundleIdentifier == "com.apple.Notes"
        func namedHit(_ hit: AXUIElement) -> AXUIElement {
            guard notes, !isPassword(hit), ["AXTextField", "AXUnknown", "AXStaticText"].contains(role(hit) ?? ""),
                let path = ancestors(of: hit, limit: 12), path.contains(where: { role($0) == "AXOutline" }),
                let cell = path.first(where: { role($0) == "AXCell" }), frame(of: cell)?.contains(point) == true else { return hit }
            return cell
        }
        let aimed = under.map(namedHit)
        let initial: ClickPlace
        if notes, let aimed, role(aimed) == "AXCell" {
            initial = ClickPlace(frame: frame(of: aimed), said: controlTexts(of: aimed), row: before.row,
                                 beside: before.beside, lines: before.lines, role: "AXCell")
        } else { initial = before }
        if once, let original = onceWindow, let latest, let under = aimed, let words = pinned?.query ?? query,
            topBounds(at: point, of: expected).map({ WindowFrames.same($0, original.bounds) }) == true,
            close?.wordless != true, initial.reachesWebText(words, enclosing: { enclosingLabels(under) }),
            menuWindows().isEmpty, !SystemDialogs.passwordPrompt(front: expected),
            !passwordFocused(), !FocusGuard.textRoles.contains(initial.role ?? ""),
            LookOnce.harmless(initial.said + [words],
                              address: directLink(under).flatMap { attribute($0, kAXURLAttribute) as? URL }, refused: refused,
                              surrounding: initial.lines + initial.row) {
            let ordinary: Bool
            if close != nil { ordinary = pinned?.ordinary == true }
            else if Browsers.isKnown(NSRunningApplication(processIdentifier: expected)?.bundleIdentifier) { ordinary = ordinaryPage }
            else {
                let read = NamedElements.walk([original.window], display: display, query: words, budget: 0.25)
                let native = initial.role == "AXImage" || (notes && initial.role == "AXCell")
                let hit = native ? read.elements.firstIndex { CFEqual($0, under) } : nil
                ordinary = read.tree.ordinary(at: point, nativeHit: hit, refused: refused) { attribute(read.elements[$0], kAXURLAttribute) as? URL }
            }
            if ordinary {
                let address = directLink(under).flatMap { attribute($0, kAXURLAttribute) as? URL }
                if let address, let link = directLink(under) {
                    let page = ancestors(of: link, limit: 100)?.last { role($0) == "AXWebArea" }
                    intendedLink = (link, address, page.flatMap { attribute($0, kAXURLAttribute) as? URL })
                }
                oncePicture = latest
                let own = mouse.last
                if pointer.leads { mouse.hide() }
                if leadUntil == nil { showingTarget = pointer.move(to: point) }
                lap("look once")
                return {
                    try checkFront()
                    guard let now = clickWindow(), CFEqual(now.window, original.window), now.bounds == original.bounds else { throw changed }
                    guard LookOnce.pointer(from: original.cursor, now: now.cursor, ours: own), !mouse.isTheUsers else {
                        throw VNCTransportError("you moved the mouse; nothing was clicked")
                    }
                    // One WindowServer snapshot for order, menus and bounds.
                    let stack = windows()
                    let top = topWindow(at: point, in: stack)
                    let other = top == expected ? nil : try await owner(at: point)
                    if let other { throw Moved(to: other, covers: true) }
                    guard LookOnce.receives(top: top, expected: expected, other: other), menuWindows(in: stack).isEmpty,
                        !children(now.window).contains(where: { role($0) == kAXSheetRole }),
                        topBounds(at: point, of: expected, in: stack).map({ WindowFrames.same($0, now.bounds) }) == true,
                        SystemDialogs.find(front: expected) == nil, !SystemDialogs.passwordPrompt(front: expected),
                        !passwordFocused() else { throw changed }
                    let previous = accessibilityLimit
                    limitAccessibility(to: 0.008)
                    defer { limitAccessibility(to: previous) }
                    let failures = unansweredReads
                    let hit = hitElement(at: point).map(namedHit)
                    let currentRole = hit.flatMap(role)
                    let names = controlTexts(of: hit)
                    let destination = directLink(hit).flatMap { attribute($0, kAXURLAttribute) as? URL }
                    let answered = currentRole != nil && failures == unansweredReads
                    if LookOnce.needsHover(answered: answered, age: pictureAt.duration(to: .now)) { throw OldPicture() }
                    if answered {
                        guard currentRole == initial.role, names == initial.said, destination == address else { throw changed }
                    } else { lap("no hit") }
                    // Don't post a separate move: Safari can retarget the link
                    // in response before AX reports the new address. The down
                    // event itself brings the mouse; check the URL last.
                    if let intendedLink, numbered || named?.numberAddress != nil || words.allSatisfy(\.isNumber) {
                        lap("link check")
                        if let current = attribute(intendedLink.element, kAXURLAttribute) as? URL {
                            guard current == intendedLink.address else { throw changed }
                        } else { throw OldPicture() }
                        lap("link address")
                    }
                    return true
                }
            }
        }
        let titleURL: URL? = {
            guard browser, agent || webClick, let query, !numbered, !joinedRow, allowedAsks.isEmpty, let under,
                before.role == "AXStaticText", before.frame?.contains(point) == true,
                let url = link(around: under, heading: true), ClickPlace.unique(query, at: target, in: was) != nil,
                let page = ancestors(of: under, limit: 200)?.first(where: { role($0) == "AXWebArea" }),
                ClickPlace.leads(url, from: attribute(page, kAXURLAttribute) as? URL) else { return nil }
            var direct = before
            direct.said = Self.texts(of: under)
            return direct.reachesWebText(query) ? url : nil
        }()
        // A status beside a list entry is not part of its identity. Pin both the hit and
        // its row; neither a recycled cell nor a different button in it can stand in.
        let listRow: AXUIElement? = {
            guard let query, !numbered, !joinedRow, !preparing, allowedAsks.isEmpty, SystemDialogs.target == nil,
                  let under, directLink(under) == nil, before.frame?.contains(point) == true,
                  before.unchangedLabel(query, from: before, element: true, refused: refused),
                  pinned != nil || ClickPlace.unique(query, at: target, in: was) != nil,
                  let path = ancestors(of: under, limit: 12) else { return nil }
            return path.first { role($0) == "AXRow" }
        }()
        func stableLabel(_ current: ClickPlace, same: Bool) -> Bool {
            guard let listRow, let query, let under, current.unchangedLabel(query, from: before, element: same, refused: refused),
                  let path = ancestors(of: under, limit: 12) else { return false }
            return path.contains { CFEqual(listRow, $0) }
        }
        let dialog = SystemDialogs.target
        let shows = (origin, scale)
        func sample() throws -> (ClickPlace, Bool) {
            let hit = hitElement(at: point)
            let still = under.flatMap { was in hit.map { CFEqual(was, $0) } } ?? false
            let current = place(hit: hit, target: target)
            try checkHit(current, hit: hit)
            if named?.requiresWhole == true, !still || current.frame != before.frame { throw changed }
            return (current, still)
        }
        func checkLink() throws {
            guard let pin, let control else { return }
            let hit = hitElement(at: point)
            guard let link = directLink(hit), CFEqual(link, control) else { throw changed }
            let still = under.flatMap { old in hit.map { CFEqual(old, $0) } } ?? false
            let current = pin.reused ? place(hit: hit, target: target) : before
            guard pin.accepts(before, current, element: still, now: attribute(link, kAXURLAttribute) as? URL),
                !pin.reused || frame(of: link) == pinned?.target?.box else { throw changed }
        }
        if pointer.leads { mouse.hide() }
        var arrivalDue: ContinuousClock.Instant?
        if let leadUntil {
            try await Task.sleep(until: leadUntil, clock: .continuous)
        } else if pointer.ready, pointer.move(to: point) {
            showingTarget = agent
            lap("glide")
            let due = ContinuousClock.now + .milliseconds(pointer.milliseconds)
            if agent || localQuestion { arrivalDue = due } else { try await Task.sleep(until: due, clock: .continuous) }
        }
        var alike = query.map { ClickPlace.several($0, was) } ?? numbered
        try checkLink()
        let (there, same) = try sample()
        guard there.same(as: before, element: same, alike: alike) || stableLabel(there, same: same) else { throw changed }
        try checkFront()
        try verifyPrepared?(false)
        hasArrived = true
        move(to: point)
        lap("place")
        // A linked card's highlight can still be fading at 150 ms. Reading it then costs two
        // more reads (and can run into the title tooltip). Don't delay unrelated clicks.
        try await pause(titleURL == nil ? 0.15 : 0.22)
        var picture: Framebuffer
        if let named {
            picture = try await compare(with: named)
        } else {
            picture = try await capture()
            if webClick || agent || localQuestion { self.hovered = (picture, .now) }
            lap("hover")
            // An answered click still hovers and takes a last look. Read again if the row looks different.
            if !preparing, onlyClick, !numbered, !agent, !strict, !joinedRow, allowedAsks.isEmpty,
               picturedMenus.isEmpty, menuWindows().isEmpty, dialog == nil, SystemDialogs.shown == nil,
               same, let query, let previousPicture, let old = seen.first, old.lines == was,
               previousPicture.revision == old.frame.revision, shows == (origin, scale),
               LookOnce.harmless(before.said + [query], address: directLink(under).flatMap { attribute($0, kAXURLAttribute) as? URL },
                                 refused: refused, surrounding: before.lines + before.row),
               let strip = ClickPlace.strip(target, lines: was, width: picture.width, height: picture.height, step: Int(scale.rounded(.up))),
               PressRules.sameStrip(query, previousPicture, picture, strip) {
                lap("same strip")
            } else if !preparing || !preparedStrip(picture) {
                onScreen = try await read(picture)
                lap("read again")
            }
        }
        if let query, !ClickPlace.stillSays(query, numbered: numbered, at: target, was: was, now: onScreen) {
            if webClick || strict { throw changed }
            // Something may only have passed by there.
            try await pause(0.1)
            picture = try await capture()
            onScreen = try await read(picture)
            lap("read once more")
            guard ClickPlace.stillSays(query, numbered: numbered, at: target, was: was, now: onScreen) else { throw changed }
        }
        guard shows == (origin, scale) else { throw changed }
        if let query { alike = ClickPlace.several(query, was, onScreen) }
        try checkLink()
        let (hovered, still) = try sample()
        guard hovered.hovered(from: before, element: still, alike: alike, at: point) || stableLabel(hovered, same: still) else { throw changed }
        arrived = before
        defer { arrived = nil }
        lap("place again")
        try await recheck()
        lap("checks again")
        if let arrivalDue { try await Task.sleep(until: arrivalDue, clock: .continuous) }
        guard SystemDialogs.target == dialog else { throw changed }
        try checkFront()
        // Accessibility may give a row's button to another row, or tell nothing: a new picture of the strip level with
        // the point costs little, and its text is read only when it looks different.
        guard let area = named?.strip ?? ClickPlace.strip(target, lines: onScreen, width: picture.width, height: picture.height,
                                                          step: Int(scale.rounded(.up))) else { throw changed }
        let level = VNCBatchPoint(x: target.x, y: target.y - area.y)
        let first = picture.cropped(to: area)
        let arrival = self.hovered
        func title(in lines: [OCRLine]) -> CGRect? {
            guard titleURL != nil, same, still, !joinedRow, let frame = before.frame, hovered.frame == frame,
                let query, let box = ClickPlace.unique(query, at: target, in: lines),
                CGRect(x: area.x, y: area.y, width: area.width, height: area.height).contains(box) else { return nil }
            // Protect both the hit and all the ink OCR matched, even if it extends beyond the hit.
            return frame.union(CGRect(x: origin.x + box.minX / scale, y: origin.y + box.minY / scale,
                                      width: box.width / scale, height: box.height / scale))
        }
        var protectedTitle = title(in: onScreen)
        let full = agent && keepPictureBounds && picturedMenus.isEmpty
        var sampled: Framebuffer?
        func takeStrip() async throws -> Framebuffer {
            guard full else { return try await capture(only: area) }
            let whole = try await capture(only: wholeScreen)
            sampled = whole
            return whole.cropped(to: area)
        }
        var known = first
        var usedPreview = false
        func preview(_ strip: Framebuffer) -> (video: CGRect, changes: CGRect)? {
            guard let protectedTitle, let titleURL, let delta = ClickEffect.differences(known, strip) else { return nil }
            let box = CGRect(x: origin.x + Double(area.x + delta.x) / scale, y: origin.y + Double(area.y + delta.y) / scale,
                             width: Double(delta.width) / scale, height: Double(delta.height) / scale)
            guard let video = playing(at: CGPoint(x: box.midX, y: box.midY), beside: protectedTitle, url: titleURL) else { return nil }
            return (video, box)
        }
        var usedLabel = false
        func unchanged(_ strip: Framebuffer) -> Bool {
            if ClickEffect.alike(strip, known) { return true }
            if listRow != nil, same, still, let box = before.frame, stableLabel(hovered, same: still) {
                let rect = CGRect(x: (box.minX - origin.x) * scale - Double(area.x),
                                  y: (box.minY - origin.y) * scale - Double(area.y),
                                  width: box.width * scale, height: box.height * scale).integral
                if CGRect(x: 0, y: 0, width: strip.width, height: strip.height).contains(rect) {
                    let own = Framebuffer.Rect(x: Int(rect.minX), y: Int(rect.minY), width: Int(rect.width), height: Int(rect.height))
                    if ClickEffect.alike(strip.cropped(to: own), first.cropped(to: own)) {
                        usedLabel = true
                        return true
                    }
                }
            }
            // Every pixel outside the video must match the last picture actually read.
            guard let match = preview(strip), match.video.contains(match.changes) else { return false }
            usedPreview = true
            return true
        }
        var texts: [OCRLine]?
        var reads = 0
        var renewed = false
        let waitForCaret = agent || localQuestion || webClick || before.role == "AXTextArea"
        return {
            try checkLink()
            // What never stands still, such as a progress bar, is read twice and no more.
            for last in [false, true] where reads < 2 || waitForCaret {
                var strip: Framebuffer
                if webClick || ((agent || localQuestion) && lastLook == nil), let arrival {
                    // The whole screen from before the click, for `ClickEffect`.
                    try await Task.sleep(for: ClickEffect.remaining(since: arrival.at))
                    let whole = try await capture(only: wholeScreen)
                    lap("last look")
                    lastLook = (whole, lastLook?.picture ?? arrival.picture)
                    if full { sampled = whole }
                    strip = whole.cropped(to: area)
                    // That takes a while, and a drawing may change unseen by accessibility: the strip once more, last.
                    if unchanged(strip) {
                        strip = try await takeStrip()
                        lap("last strip")
                    }
                } else {
                    strip = try await takeStrip()
                }
                if unchanged(strip) { break }
                if waitForCaret {
                    let now = try await ClickEffect.strip(strip, known: known, first: first, width: Int(4 * scale), capture: takeStrip)
                    if now.isSame { break }
                    if let unread = now.toRead { strip = unread }
                    if now.hasReturned {
                        guard reads < 2 else { throw changed }
                        reads += 1
                        // From before the wait: what happened since is not the click's doing.
                        lastLook = nil
                        return false
                    }
                }
                lap("strip changed")
                // Re-reading a strip alone cannot prove the two fragments still belong to that row.
                guard !joinedRow, reads < 2 else { throw changed }
                if let named {
                    try await reread(strip, of: named)
                    known = strip
                    reads += 1
                    return false
                }
                // For the agent the hover reading includes the entire line already. Read only the new strip,
                // not the old picture again while an insertion point blinks on and off.
                let old = if agent { onScreen } else if let texts { texts } else { try await WrangleVNC.recognizeText(first) }
                texts = old
                let fresh = try await WrangleVNC.recognizeText(sampled ?? strip)
                lap("strip checked")
                let placed = sampled == nil ? Close.placed(fresh, in: area) : fresh
                var agrees = ClickPlace.stillLevel(query, alike: agent || alike, at: agent ? target : level, was: old,
                                                  now: agent ? placed : fresh,
                                                  uniqueHit: agent && !numbered && !alike && same && still && !before.said.isEmpty
                                                      && (!browser || ordinaryPage) && !FocusGuard.textRoles.contains(before.role ?? "")
                                                      && LookOnce.allowsClock(answered: !allowedAsks.isEmpty,
                                                          words: before.said + before.lines + before.row,
                                                          address: directLink(under).flatMap { attribute($0, kAXURLAttribute) as? URL },
                                                          refused: refused))
                // A tooltip can arrive at the same time. Keep the full row check, leaving out only
                // entire lines inside the video. Neither picture may borrow a word from it.
                if !agrees, let query, let current = title(in: placed), let match = preview(strip),
                    !current.intersects(match.video) {
                    let pixels = CGRect(x: (match.video.minX - origin.x) * scale, y: (match.video.minY - origin.y) * scale,
                                        width: match.video.width * scale, height: match.video.height * scale)
                    agrees = ClickPlace.sameCaption(query, at: target, outside: pixels,
                                                    was: agent ? old : Close.placed(old, in: area), now: placed)
                    if agrees { usedPreview = true }
                }
                if agrees {
                    // A tooltip may have appeared too. Only after the ordinary row comparison
                    // succeeds, and only if this reading still finds the words just here.
                    if protectedTitle != nil { protectedTitle = title(in: placed) }
                    known = strip
                    reads += 1
                    return false
                }
                if last || webClick || strict { throw changed }
                try await pause(0.1)
            }
            // Last, as it is the quickest: a row may have come while that picture was taken.
            try checkFront()
            if usedPreview {
                guard let under, link(around: under, heading: true) == titleURL else { throw changed }
            }
            let (now, element) = try sample()
            if usedPreview, !element || now.frame != before.frame || now.said != before.said { throw changed }
            if usedLabel {
                guard stableLabel(now, same: element) else { throw changed }
                return true
            }
            // Also with the first record, so that small changes do not add up.
            guard now.hovered(from: hovered, element: element, alike: alike, at: point),
                now.hovered(from: before, element: element, alike: alike, at: point), now.provable(element: element)
            else { throw changed }
            // Another thing that says the same may be in another row that says the same: a newer picture tells.
            if alike, !element, !renewed {
                renewed = true
                return false
            }
            return true
        }
    }

    /// What a click at a point would land on, to tell it from what is there later.
    private static func place(at point: CGPoint, target: VNCBatchPoint) -> ClickPlace {
        place(hit: hitElement(at: point), target: target)
    }

    private static func place(hit: AXUIElement?, target: VNCBatchPoint) -> ClickPlace {
        let said = controlTexts(of: hit)
        return ClickPlace(frame: hit.flatMap(frame(of:)), said: said, row: rowTexts(around: hit, said: said),
                          beside: ClickPlace.beside(target, lines: onScreen), lines: linesAt(target), role: hit.flatMap(role))
    }

    /// Each label of the nearest link, button or heading around a hit: its own texts, and what it shows as one.
    private static func enclosingLabels(_ hit: AXUIElement) -> [String] {
        let (label, complete) = enclosing(hit, in: ["AXLink", "AXButton", "AXHeading"])
        return complete ? label : []
    }

    /// Quick, as it is also asked right before a press.
    private static func enclosing(_ hit: AXUIElement, in roles: Set<String>, levels: Int = 6, limit: Int = 60)
        -> (labels: [String], complete: Bool)
    {
        let budget = readDeadline
        readDeadline = min(budget, Date().addingTimeInterval(0.3))
        defer { readDeadline = budget }
        var node = hit
        for _ in 0..<levels {
            guard !expired, let parent = element(attribute(node, kAXParentAttribute)), let role = role(parent),
                !ClickPlace.wide.contains(role) else { break }
            if roles.contains(role) {
                let label = walk(parent, limit: limit)
                let shown = label.items.filter { $0.role == "AXStaticText" }.flatMap(\.texts).joined(separator: " ")
                return (texts(of: parent) + [shown], label.complete)
            }
            if FocusGuard.controlRoles.contains(role) { break }
            node = parent
        }
        return ([], !expired)
    }

    /// The text of the row a control is in: the nearest thing around it that says more than it does. The buttons
    /// beside it do not count, as every row has the same ones.
    private static func rowTexts(around hit: AXUIElement?, said: [String]) -> [String] {
        var node = hit
        for _ in 0..<6 {
            guard let parent = node.flatMap({ element(attribute($0, kAXParentAttribute)) }),
                !ClickPlace.wide.contains(role(parent) ?? "")
            else { break }
            let more = walk(parent, limit: 60).items
                .filter { !$0.inControl && !FocusGuard.controlRoles.contains($0.role ?? "") }
                .flatMap(\.texts).filter { !said.contains($0) }
            if !FocusGuard.nonBlank(more).isEmpty { return FocusGuard.nonBlank(more) }
            node = parent
        }
        return []
    }

    /// A page itself can have focus; that is not a password field. Caption
    /// privacy, in contrast, needs positive evidence of a readable text field.
    static func passwordFocused() -> Bool {
        if IsSecureEventInputEnabled() { return true }
        guard let focused = element(attribute(AXUIElementCreateApplication(expected), kAXFocusedUIElementAttribute)) else { return false }
        return isPassword(focused)
    }

    /// Whether a caption may only count what is typed: a password field, one named like it, or no field that reads.
    private static func secretFocus() -> Bool {
        limitAccessibility()
        guard !IsSecureEventInputEnabled(),
            let field = element(attribute(AXUIElementCreateApplication(expected), kAXFocusedUIElementAttribute)),
            FocusGuard.textRoles.contains(role(field) ?? ""), !isPassword(field)
        else { return true }
        return AgentPointer.namesSecret(fieldNames(field))
    }

    static func selection(in field: AXUIElement) -> CFRange? {
        var range = CFRange()
        guard let value = axValue(attribute(field, kAXSelectedTextRangeAttribute)),
              AXValueGetValue(value, .cfRange, &range), range.length > 0 else { return nil }
        return range
    }

    private static func fieldNames(_ field: AXUIElement) -> [String] {
        var names = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXIdentifierAttribute]
            .compactMap { attribute(field, $0) as? String }
        if let label = element(attribute(field, kAXTitleUIElementAttribute)) {
            names += [kAXTitleAttribute, kAXValueAttribute].compactMap { attribute(label, $0) as? String }
        }
        return names
    }

    static func pause(_ seconds: Double) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    // MARK: Input

    private static let codes: [UInt32: Int] = [
        Keysyms.return: kVK_Return, Keysyms.tab: kVK_Tab, Keysyms.escape: kVK_Escape, 0x20: kVK_Space,
        Keysyms.backspace: kVK_Delete, Keysyms.delete: kVK_ForwardDelete, Keysyms.home: kVK_Home,
        Keysyms.end: kVK_End, Keysyms.pageUp: kVK_PageUp, Keysyms.pageDown: kVK_PageDown,
        Keysyms.left: kVK_LeftArrow, Keysyms.right: kVK_RightArrow, Keysyms.up: kVK_UpArrow,
        Keysyms.down: kVK_DownArrow,
        0xFFBE: kVK_F1, 0xFFBF: kVK_F2, 0xFFC0: kVK_F3, 0xFFC1: kVK_F4, 0xFFC2: kVK_F5, 0xFFC3: kVK_F6,
        0xFFC4: kVK_F7, 0xFFC5: kVK_F8, 0xFFC6: kVK_F9, 0xFFC7: kVK_F10, 0xFFC8: kVK_F11, 0xFFC9: kVK_F12,
    ]
    private static let flags: [UInt32: CGEventFlags] = [
        Keysyms.meta: .maskCommand, Keysyms.control: .maskControl, Keysyms.alt: .maskAlternate,
        Keysyms.shift: .maskShift,
    ]

    /// Which key gives a character depends on the keyboard layout: cmd+t is not the same key on Dvorak.
    private static let layout: [String: (code: Int, shift: Bool)] = {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
            let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var found: [String: (code: Int, shift: Bool)] = [:]
        data.withUnsafeBytes { bytes in
            guard let keyboard = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            for shift in [false, true] {
                for code in 0..<Int(kVK_ANSI_KeypadDecimal) {
                    var dead: UInt32 = 0
                    var length = 0
                    var characters = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(
                        keyboard, UInt16(code), UInt16(kUCKeyActionDown), shift ? UInt32(shiftKey >> 8) : 0,
                        UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &characters)
                    guard status == noErr, length > 0 else { continue }
                    let text = String(utf16CodeUnits: characters, count: length)
                    if found[text] == nil { found[text] = (code, shift) }
                }
            }
        }
        return found
    }()

    private static func key(for keysyms: [UInt32], combo: String) throws -> (code: Int, held: CGEventFlags) {
        guard let last = keysyms.last else { throw VNCUsageError(usage) }
        var held = keysyms.dropLast().reduce(into: CGEventFlags()) { $0.formUnion(flags[$1] ?? []) }
        let code: Int
        if let named = codes[last] {
            code = named
        } else if let key = (held.isEmpty ? layout[text(of: last)] : nil) ?? layout[text(of: last).lowercased()]
            ?? layout[text(of: last)]
        {
            code = key.code
            if key.shift { held.insert(.maskShift) }
        } else {
            throw VNCUsageError("this keyboard has no key for \(combo)")
        }
        return (code, held)
    }

    private static func press(_ keysyms: [UInt32], combo: String) throws {
        precondition(!checkOnly, "--check-only never sends")
        let (code, held) = try key(for: keysyms, combo: combo)
        // Modifiers are pressed and let go as keys of their own. Setting only the flags on the key, up and
        // down, leaves macOS believing Command is still held, for the user's own typing too.
        let modifiers = modifierKeys.filter { held.contains($0.flag) }
        var now: CGEventFlags = []
        for modifier in modifiers {
            now.insert(modifier.flag)
            post(modifier.code, down: true, flags: now)
        }
        // Sent all at once, the app now and then never got a shortcut (12 in 100 in a VM with the blue pointer up, and
        // none with these pauses). Too short for the keyboard to go anywhere else, so nothing is checked again.
        for down in [true, false] {
            usleep(15_000)
            post(code, down: down, flags: now)
        }
        usleep(15_000)
        for modifier in modifiers.reversed() {
            now.remove(modifier.flag)
            post(modifier.code, down: false, flags: now)
        }
        markInputSent()
    }

    private static let modifierKeys: [(flag: CGEventFlags, code: Int)] = [
        (.maskControl, kVK_Control), (.maskAlternate, kVK_Option), (.maskShift, kVK_Shift),
        (.maskCommand, kVK_Command),
    ]

    private static func post(_ code: Int, down: Bool, flags: CGEventFlags) {
        precondition(!checkOnly, "--check-only never sends")
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)
        // Arrows and page keys carry marks of their own, which stay.
        let own = event?.flags.intersection([.maskSecondaryFn, .maskNumericPad]) ?? []
        event?.flags = flags.union(own)
        event?.post(tap: .cghidEventTap)
        held.key(code, down: down)
    }

    private static func text(of keysym: UInt32) -> String {
        switch keysym {
        case Keysyms.return: return "\n"
        case Keysyms.tab: return "\t"
        default: return Unicode.Scalar(keysym >= 0x0100_0000 ? keysym - 0x0100_0000 : keysym).map(String.init) ?? ""
        }
    }

    private static func verifyTerminalInput() throws {
        guard let requiredInput else { return }
        let snapshot = try terminalInput(expected)
        guard snapshot["token"] == requiredInput else { throw blocked("the terminal input changed") }
    }

    /// Insert multiline text literally in a terminal editor: the terminal wraps a paste in bracketed
    /// paste (ESC[200~ ... ESC[201~), which Neovim and Vim insert without auto-indent or auto-pairs.
    /// The user's clipboard is put back exactly as it was.
    private static func pasteBracket(_ text: String) throws {
        precondition(!checkOnly, "--check-only never sends")
        try checkFront()
        try checkNoPassword()
        let pasteboard = NSPasteboard.general
        let saved = (pasteboard.pasteboardItems ?? []).map { item -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        defer {
            pasteboard.clearContents()
            if !saved.isEmpty { pasteboard.writeObjects(saved) }
        }
        let keysyms = try VNCInput.parseKeyCombo("super+v")
        try press(keysyms, combo: "super+v")
        usleep(350_000)
    }

    private static func type(_ characters: [String], first: Bool) async throws {
        precondition(!checkOnly, "--check-only never sends")
        for (index, character) in characters.enumerated() {
            if requireSite != nil,
               SiteCheck.typingDue(sent: inputSent, character: character,
                                   sinceLast: Date().timeIntervalSince(lastSiteCheck)) {
                try checkSiteBeforeInput()
                lastSiteCheck = Date()
            }
            // Every time, so that text does not run on into an app or a password field that has just appeared.
            try checkFront()
            try checkNoPassword()
            if strict, nativeMenu().open { throw VNCTransportError(OpenMenu.noKeys) }
            try checkFocus(.type, enter: character == "\n", askable: first && index == 0)
            if let code = ["\n": kVK_Return, "\t": kVK_Tab][character] {
                try press([code == kVK_Return ? Keysyms.return : Keysyms.tab], combo: "")
            } else {
                let units = Array(character.utf16)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                    event?.flags = []
                    event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    event?.post(tap: .cghidEventTap)
                }
                markInputSent()
            }
            try await pause(0.008)
        }
    }

    /// Leave the seek preview before checking the clock, unless the user took the mouse.
    static func leavePreview(_ home: CGPoint?) {
        if let home, !mouse.isTheUsers, (try? checkFront()) != nil { move(to: home) }
    }

    private static func move(to point: CGPoint) {
        precondition(!checkOnly, "--check-only never sends")
        mouse.put(at: point)
        post(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left))
    }

    private static func post(_ event: CGEvent?) {
        event?.setIntegerValueField(.eventSourceUserData, value: PointerHome.mark)
        event?.post(tap: .cghidEventTap)
    }

    /// `sure` throws when what is under the point is not what was checked, and is false when that took long enough for
    /// the other checks to be made again.
    /// `arrived`: the mouse is there already, and has been long enough for the page to answer.
    static func click(at point: CGPoint, right: Bool, count: Int, arrived: Bool = false,
                              sure: () async throws -> Bool) async throws {
        precondition(!checkOnly, "--check-only never sends")
        let button: CGMouseButton = right ? .right : .left
        if !arrived {
            move(to: point)
            try await pause(0.05)
        }
        for number in 1...max(1, count) {
            var done = false
            while !done {
                if number == 1 { try checkSiteBeforeInput() }
                try checkFront()
                if oncePicture != nil {
                    // The single bounded AX hit in sure also checks the target.
                    // Never loop or fall through to the hover path after committing.
                    guard count == 1, !right, try await sure() else { throw changed }
                    break
                }
                let other = try await owner(at: point)
                let lines = linesAt(VNCBatchPoint(x: Int((point.x - origin.x) * scale), y: Int((point.y - origin.y) * scale)))
                let inDialog = try SystemDialogs.takes(point, other: other, front: expected, lines: lines, agent: strict,
                                                       allowed: allowedAsks)
                if !inDialog, let other { throw Moved(to: other, covers: true) }
                if pinned { try checkFront() }
                do {
                    try checkControl(at: point, askable: number == 1)
                } catch let refusal as NamedRefusal where number > 1 {
                    throw VNCTransportError("clicked once, then stopped: \(refusal.note)")
                } catch let error as VNCTransportError where number > 1 {
                    let why = error.message.replacingOccurrences(of: "; nothing was clicked", with: "")
                    throw VNCTransportError("clicked once, then stopped: \(why)")
                }
                done = number == 1 ? try await ClickPlace.confirmed(
                    owner: other, sure: sure, ownerNow: { try await owner(at: point) }, changed: changed) : true
            }
            if !picturedMenus.isEmpty { try checkControl(at: point, askable: true) }
            try verifyPrepared?(true)
            isDown = true
            if number == 1 {
                lap("down")
                pointer.click(at: point)
            }
            for type: CGEventType in right ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
                let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)
                event?.setIntegerValueField(.mouseEventClickState, value: Int64(number))
                mouse.put(at: point)
                post(event)
                held.mouse(right ? 1 : 0, down: type == .rightMouseDown || type == .leftMouseDown)
                if type == .leftMouseDown, let intendedLink {
                    // Observe during the existing pause. Nothing here can cancel mouse-up.
                    try await pause(0.012)
                    let previous = accessibilityLimit
                    limitAccessibility(to: 0.008)
                    let current = attribute(intendedLink.element, kAXURLAttribute) as? URL
                    limitAccessibility(to: previous)
                    linkChanged = current != nil && current != intendedLink.address
                    try await pause(0.008)
                } else { try await pause(0.02) }
            }
            markInputSent()
        }
    }

    // MARK: Selecting text

    /// Selects text by accessibility where the app gives it, and checks it; else by a click before it and a
    /// Shift-click after it, where the screen reads so. Returns what to add to the line about the step.
    private static func select(_ wanted: TextSelection) async throws -> String? {
        precondition(!checkOnly, "--check-only never sends")
        try checkFront()
        try checkNoPassword()
        let app = AXUIElementCreateApplication(expected)
        wake(app)
        limitAccessibility()
        for fields in [[element(attribute(app, kAXFocusedUIElementAttribute))].compactMap { $0 }, textFields(in: app)] {
            var several = 0
            var found: [(field: AXUIElement, range: NSRange, text: String)] = []
            for field in fields where FocusGuard.textRoles.contains(role(field) ?? "") && !isPassword(field)
                && !FocusGuard.isAddressField(identifier: attribute(field, kAXIdentifierAttribute) as? String, texts: texts(of: field))
            {
                guard let text = attribute(field, kAXValueAttribute) as? String, text.utf16.count <= 2_000_000 else { continue }
                switch wanted.range(in: text) {
                case .range(let range): found.append((field, range, (text as NSString).substring(with: range)))
                case .ambiguous(let count): several += count
                case .none: break
                }
            }
            if found.count + several > 1 { throw ambiguous(found.count + several) }
            if let only = found.first {
                if try await select(only.range, reading: only.text, in: only.field, of: app) { return nil }
                break
            }
        }
        return try await selectOnScreen(wanted)
    }

    private static func ambiguous(_ count: Int) -> VNCTransportError {
        VNCTransportError("\(count) places read so; nothing was selected. Say more of the words, or which one (the second …)")
    }

    /// The text fields of the window in front, a bounded number of elements within the budget.
    private static func textFields(in app: AXUIElement) -> [AXUIElement] {
        guard let window = element(attribute(app, kAXFocusedWindowAttribute)) else { return [] }
        var queue = [window]
        var found: [AXUIElement] = []
        var index = 0
        let deadline = Date().addingTimeInterval(readBudget)
        while index < min(queue.count, 600), Date() < deadline {
            let node = queue[index]
            index += 1
            if FocusGuard.textRoles.contains(role(node) ?? "") { found.append(node) } else { queue += children(node) }
        }
        return found
    }

    /// False when the app does not take it, which leaves the mouse.
    private static func select(_ range: NSRange, reading text: String, in field: AXUIElement, of app: AXUIElement)
        async throws -> Bool
    {
        var wanted = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &wanted) else { return false }
        try checkSiteBeforeInput()
        try checkFront()
        let has = { element(attribute(app, kAXFocusedUIElementAttribute)).map { CFEqual($0, field) } ?? false }
        if !has() { AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) }
        guard AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value) == .success else { return false }
        markInputSent()
        for _ in 0..<20 {
            // A copy goes to what has the keyboard, so the field must have it too.
            if has(), attribute(field, kAXSelectedTextAttribute) as? String == text { return true }
            try await pause(0.03)
        }
        return false
    }

    private static func selectOnScreen(_ wanted: TextSelection) async throws -> String? {
        if let unit = wanted.unit {
            throw VNCTransportError(
                "that \(unit.rawValue) is not in a text field this can read; select from \"its first words\" to \"its last words\"")
        }
        guard CGPreflightScreenCaptureAccess() else { throw VNCTransportError("cannot find that text, and may not see the screen") }
        onScreen = try await read(try await capture())
        let points: [CGPoint]
        switch wanted.onScreen(onScreen) {
        case .none: throw VNCTransportError("that text is not on the screen; nothing was selected")
        case .ambiguous(let count): throw ambiguous(count)
        case .points(let from, let to):
            points = [from, to].map { CGPoint(x: origin.x + $0.x / scale, y: origin.y + $0.y / scale) }
        }
        // Both ends are looked at before either is pressed.
        await overlayStarted()
        for point in points { try checkText(at: point) }
        try await glide(to: points[0]) { try checkText(at: points[0]) }
        try await press(at: points[0], extending: false)
        try await pause(0.15)
        try await press(at: points[1], extending: true)
        try await pause(0.2)
        guard let now = selectedText(at: points[0]) else { return "but it cannot be checked: look at the picture before you go on" }
        guard wanted.matches(selected: now) else {
            throw VNCTransportError("other text was selected than asked for; look at the picture")
        }
        return nil
    }

    private static func checkText(at point: CGPoint) throws {
        limitAccessibility()
        guard let hit = hitElement(at: point), !isPassword(hit), let above = ancestors(of: hit),
            FocusGuard.selectableText(([hit] + above).map { role($0) ?? "" }, pressable: ([hit] + above).prefix(3).contains(where: pressable)),
            !FocusGuard.isAddressField(identifier: attribute(hit, kAXIdentifierAttribute) as? String, texts: texts(of: hit))
        else { throw VNCTransportError("that text is on a link, a button or something unreadable; nothing was selected") }
    }

    /// Whether a click there would do something. A page or a window that takes clicks says nothing about its text.
    private static func pressable(_ element: AXUIElement) -> Bool {
        if ["AXWebArea", "AXWindow", "AXApplication"].contains(role(element) ?? "") { return false }
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return true }
        return (names as? [String])?.contains(kAXPressAction) ?? true
    }

    /// One press of the left button on text; with Shift it stretches the selection to there.
    private static func press(at point: CGPoint, extending: Bool) async throws {
        precondition(!checkOnly, "--check-only never sends")
        move(to: point)
        try await pause(0.05)
        try checkSiteBeforeInput()
        try checkFront()
        try checkNoPassword()
        if let other = try await owner(at: point) { throw Moved(to: other, covers: true) }
        try checkText(at: point)
        for type: CGEventType in [.leftMouseDown, .leftMouseUp] {
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            event?.flags = extending ? .maskShift : []
            event?.setIntegerValueField(.mouseEventClickState, value: 1)
            mouse.put(at: point)
            post(event)
            held.mouse(0, down: type == .leftMouseDown)
            try await pause(0.03)
        }
        markInputSent()
    }

    /// The text selected around a point: what the element there, or what it is in, says of its selection. A web
    /// page gives it by its text markers.
    private static func selectedText(at point: CGPoint) -> String? {
        guard let hit = hitElement(at: point) else { return nil }
        for node in [hit] + (ancestors(of: hit) ?? []) {
            if let text = attribute(node, kAXSelectedTextAttribute) as? String, !text.isEmpty { return text }
            guard let markers = attribute(node, "AXSelectedTextMarkerRange") else { continue }
            var text: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(node, "AXStringForTextMarkerRange" as CFString, markers, &text) == .success,
                let text = text as? String, !text.isEmpty { return text }
        }
        return nil
    }

    /// The nearest scroll area under the wheel, never a background window's scrollbar.
    private static func scrollPosition(at point: CGPoint) -> (bar: AXUIElement, value: Double)? {
        let previous = accessibilityLimit
        limitAccessibility(to: 0.015)
        defer { limitAccessibility(to: previous) }
        var node = hitElement(at: point)
        for _ in 0..<16 {
            guard let current = node else { break }
            if role(current) == "AXScrollArea" {
                guard let bar = element(attribute(current, kAXVerticalScrollBarAttribute)),
                      role(bar) == "AXScrollBar", let value = attribute(bar, kAXValueAttribute) as? Double,
                      (0...1).contains(value) else { return nil }
                return (bar, value)
            }
            node = element(attribute(current, kAXParentAttribute))
        }
        return nil
    }

    private static func wheel(_ to: WheelMove, by share: Double?, last: Bool) async throws -> String? {
        precondition(!checkOnly, "--check-only never sends")
        try checkSiteBeforeInput()
        try checkFront()
        guard let window = frontWindow(of: expected) else {
            throw VNCTransportError("\(name(of: expected)) shows no window to scroll")
        }
        let sees = CGPreflightScreenCaptureAccess()
        let cursor = MacCursor.place
        // An app that hangs while it scrolls must not hold up a "stop".
        func briefly<Value>(_ limit: Float, _ read: () -> Value) -> Value {
            let previous = accessibilityLimit
            limitAccessibility(to: limit)
            defer { limitAccessibility(to: previous) }
            return read()
        }
        let pane = briefly(0.025) { wheelPane(window: window, cursor: cursor, to: to) }
        func landing(_ preferred: CGPoint?) -> CGPoint? {
            // Drawing what came into view, an app takes a moment to answer.
            let deadline = ContinuousClock.now + .milliseconds(500)
            return briefly(0.15) {
                WheelTarget.safePoint(in: pane?.target.box ?? window, cursor: preferred) {
                    wheelSafe(at: $0, in: pane, window: window, until: deadline)
                }
            }
        }
        /// The app may still be drawing what an earlier scroll brought.
        func patiently(_ preferred: CGPoint?) async throws -> CGPoint? {
            for attempt in 0..<4 {
                if attempt > 0 { try await pause(0.05) }
                if let found = landing(preferred) { return found }
            }
            return nil
        }
        let safe = try await patiently(pane == nil ? nil : cursor)
        let unsafe = "Could not find a safe place to scroll"
        guard var point = safe else { return unsafe }
        let end = to == .top || to == .bottom
        let already = to == .top || to == .up ? "Already at the top" : "Already at the bottom"
        // Up and down always turn the wheel: a program in a terminal, a box in a page or a page that loads more
        // can move although the bar is at its end.
        if end, let pane, pane.target.atEnd(to) || pane.onlyOppositePage(to) {
            try checkFront()
            if let other = try await owner(at: point) { throw Moved(to: other, covers: true) }
            return already
        }
        let position = sees && last ? scrollPosition(at: point) : nil
        let anchorBefore = !strict && !end ? pane?.anchor() : nil
        let tracksContent = !strict && (pane?.target.content != nil || anchorBefore != nil)
        let before = sees && (strict || position == nil) && !tracksContent && !(end && pane != nil) ? try await capture() : nil
        try checkFront()
        // The mouse goes back to where the step before left it, so that nothing it happens to rest on pops up.
        var home = CGEvent(source: nil)?.location
        let back = { if let place = home, !mouse.isTheUsers { move(to: place) } }
        if pointer.leads { mouse.hide() }
        move(to: point)
        defer { back() }
        try await pause(0.05)
        if let other = try await owner(at: point) { throw Moved(to: other, covers: true) }
        _ = pointer.move(to: point)
        pointer.scroll(up: to == .up || to == .top)
        let turns = to.turns(by: share, height: Double(pane?.target.box.height ?? window.height))
        /// Checks the whole way from the pointer up to the pane, and moves on to another point if a control is there.
        func settle() async throws -> Bool {
            for attempt in 0...2 {
                guard let next = try await patiently(point) else { return false }
                if next == point { return true }
                guard attempt < 2 else { return false }
                if let other = try await owner(at: next) { throw Moved(to: other, covers: true) }
                try checkFront()
                guard !mouse.isTheUsers else { throw VNCTransportError("you moved the mouse; stopped scrolling") }
                point = next
                move(to: point)
                try await pause(0.05)
            }
            return false
        }
        func postTurns(_ turns: ArraySlice<Int32>) async throws -> Bool {
            try checkSiteBeforeInput()
            for (index, turn) in turns.enumerated() {
                try checkFront()
                // A control may come under the pointer between turns. An app that is drawing answers slowly, so the
                // whole way is checked only before the first turn and when a brief look finds a control.
                if index == 0 || briefly(0.025, { controlTakesWheel(at: point) }) {
                    guard try await settle() else { return false }
                }
                try checkFront()
                guard !mouse.isTheUsers else { throw VNCTransportError("you moved the mouse; stopped scrolling") }
                CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                        wheel1: turn, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
                markInputSent()
                try await pause(0.012)
            }
            return true
        }
        if end, let pane {
            var anchor = pane.anchor()
            var unchanged = 0
            for attempt in 0..<5 {
                try checkFront()
                guard frontWindow(of: expected) == window else { throw VNCTransportError("the window moved; stopped scrolling") }
                if let other = try await owner(at: point) { throw Moved(to: other, covers: true) }
                // Some virtual lists spring back after a very large delta. Give them
                // smaller turns before treating a stationary cell as an end stop.
                if attempt > 0, anchor != nil {
                    let distance = Int32(min(3000, pane.target.box.height * 2))
                    guard try await postTurns(Array(repeating: to == .top ? distance : -distance, count: 4)[...]) else { return unsafe }
                } else if try await !postTurns(turns.prefix(4)) { return unsafe }
                try await pause(0.18)
                let now = pane.refreshed()
                if now.atEnd(to) || pane.onlyOppositePage(to) { return nil }
                let next = pane.anchor()
                if let anchor, let next, CFEqual(anchor.0, next.0), anchor.1 == next.1 {
                    unchanged += 1
                    if unchanged == 3, to == .top { return attempt == 2 ? already : nil }
                } else { unchanged = 0 }
                anchor = next
            }
            return "could not verify the \(to.rawValue)"
        }
        guard try await postTurns(turns[...]) else { return unsafe }
        func still() -> String {
            guard let pane, pane.refreshed().atEnd(to) || pane.onlyOppositePage(to) else { return "but nothing moved" }
            return already
        }
        back()
        home = nil
        let deadline = ContinuousClock.now + .milliseconds(250)
        if tracksContent, let pane {
            repeat {
                guard frontmost() == expected, frontWindow(of: expected) == window else { return nil }
                if let anchorBefore, let now = pane.anchor() {
                    if !CFEqual(anchorBefore.0, now.0) || anchorBefore.1 != now.1 { return nil }
                } else if let content = pane.target.content, let now = frame(of: pane.element), now != content { return nil }
                try await pause(0.04)
            } while ContinuousClock.now < deadline
            return still()
        }
        var directional = false
        if let position {
            repeat {
                guard frontmost() == expected, frontWindow(of: expected) == window,
                      let now = scrollPosition(at: point), CFEqual(position.bar, now.bar) else { break }
                if now.value != position.value {
                    if !strict { return nil }
                    directional = share == nil && to.proven(from: position.value, to: now.value)
                    break
                }
                if ContinuousClock.now >= deadline {
                    if !strict { return still() }
                    break
                }
                try await pause(0.04)
            } while true
        }
        guard let before else { return nil }
        try await Task.sleep(until: deadline, clock: .continuous)
        let after = try await capture()
        let moved = changed(before, after, in: window.offsetBy(dx: -origin.x, dy: -origin.y))
        // A blink, animation or replaced window alone is not proof of scrolling.
        if directional, moved, before.width == after.width, before.height == after.height,
           frontmost() == expected, frontWindow(of: expected) == window,
           let position, let now = scrollPosition(at: point), CFEqual(position.bar, now.bar),
           to.proven(from: position.value, to: now.value) { observedStep = "wheel" }
        return moved ? nil : still()
    }

    /// More than a blinking cursor: over one in 200 of the window's pixels.
    private static func changed(_ before: Framebuffer, _ after: Framebuffer, in area: CGRect) -> Bool {
        guard before.width == after.width, before.height == after.height else { return true }
        var different = 0
        var looked = 0
        for y in stride(from: max(0, Int(area.minY * scale)), to: min(after.height, Int(area.maxY * scale)), by: 3) {
            for x in stride(from: max(0, Int(area.minX * scale)), to: min(after.width, Int(area.maxX * scale)), by: 3) {
                looked += 1
                if before.pixel(x: x, y: y) != after.pixel(x: x, y: y) { different += 1 }
            }
        }
        return different * 200 > looked
    }

    /// Who would get a click here, if not the app: pictures leave other apps out, so a notification or a
    /// floating window over the target does not show in them.
    private static func owner(at point: CGPoint) async throws -> pid_t? {
        var hit: AXUIElement?
        // An app asked for the first time may not answer at once.
        for attempt in 0..<4 where hit == nil {
            if attempt > 0 { try await pause(0.05) }
            AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
        }
        guard var node = hit else { return topWindow(at: point).flatMap { $0 == expected ? nil : $0 } }
        // What a page shows can belong to a helper process; its window belongs to the app.
        var pid: pid_t = 0
        for _ in 0..<60 {
            AXUIElementGetPid(node, &pid)
            if pid == expected { return nil }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &parent) == .success,
                let parent, CFGetTypeID(parent) == AXUIElementGetTypeID()
            else { break }
            node = parent as! AXUIElement
        }
        return pid
    }

    private static func topWindow(at point: CGPoint, in stack: [[String: Any]]? = nil) -> pid_t? {
        // The Dock keeps a see-through window over the whole screen, which clicks pass through.
        (stack ?? windows()).first {
            bounds(of: $0).contains(point) && $0[kCGWindowOwnerName as String] as? String != "Dock"
        }?[kCGWindowOwnerPID as String] as? pid_t
    }

    /// The app's own window that is on top at the point.
    static func topBounds(at point: CGPoint, of pid: pid_t, in stack: [[String: Any]]? = nil) -> CGRect? {
        (stack ?? windows()).first { $0[kCGWindowOwnerPID as String] as? pid_t == pid && bounds(of: $0).contains(point) }.map(bounds)
    }

    /// Front to back, without the overlay that shows the pointer: clicks pass through it.
    static func windows() -> [[String: Any]] {
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []).filter {
                !AgentPointer.isOverlay(owner: $0[kCGWindowOwnerName as String] as? String,
                                        layer: $0[kCGWindowLayer as String] as? Int)
            }
    }

    private static func windowNumbers() -> Set<Int> {
        Set(windows().compactMap { $0[kCGWindowNumber as String] as? Int })
    }

    static func bounds(of window: [String: Any]) -> CGRect {
        (window[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .null
    }

    // MARK: Looking

    /// The app in front, a dialog on top of it and the menu bar, and nothing else: a click by text must not land in another app.
    private static func picture() async throws -> CGImage {
        let filter = try look(at: try await Shareable.now().content).filter
        looked = filter
        inset = .zero
        if agentClick, SystemDialogs.shown == nil {
            let boxes = windows().filter { $0[kCGWindowOwnerPID as String] as? pid_t == expected }.map(bounds)
            let area = AgentPicture.search(display: display, windows: boxes, menus: picturedMenus.map(\.box),
                                           bar: NSStatusBar.system.thickness.rounded(.up))
            inset = CGPoint(x: area.minX - origin.x, y: area.minY - origin.y)
            origin = area.origin
            displaySize = area.size
        }
        return try await picture(filter, of: CGRect(origin: inset, size: displaySize))
    }

    /// Made once and only read after.
    private struct Shareable: @unchecked Sendable {
        let content: SCShareableContent
        static func now() async throws -> Shareable {
            Shareable(content: try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true))
        }
    }

    /// What to take a picture of, and where that is.
    private static func look(at content: SCShareableContent) throws -> (filter: SCContentFilter, size: CGSize) {
        let pid = expected == 0 ? frontmost() : expected
        let held = SystemDialogs.content(front: pid, in: content)
        guard !held.apps.isEmpty else {
            throw VNCTransportError("\(name(of: pid)) shows no window")
        }
        let middle = held.middle ?? frontWindow(of: pid).map { CGPoint(x: $0.midX, y: $0.midY) }
        guard let display = content.displays.first(where: { screen in middle.map(screen.frame.contains) ?? true })
            ?? content.displays.first
        else { throw VNCTransportError("there is no display") }
        let filter = SCContentFilter(display: display, including: held.apps, exceptingWindows: held.without)
        if #available(macOS 14.2, *) { filter.includeMenuBar = true }
        scale = Double(filter.pointPixelScale)
        origin = display.frame.origin
        displaySize = display.frame.size
        return (filter, display.frame.size)
    }

    /// All of the last picture, in its pixels.
    private static var wholeScreen: Framebuffer.Rect {
        .init(x: 0, y: 0, width: Int(displaySize.width * scale), height: Int(displaySize.height * scale))
    }

    /// What the last picture was taken of. Finding that out again takes longer than a small picture.
    private static var looked: SCContentFilter?

    private static func picture(_ filter: SCContentFilter, of part: CGRect, model: Bool = false) async throws -> CGImage {
        let configuration = SCStreamConfiguration()
        // Without this macOS crops to what it draws and moves it to the corner: with no menu bar in the
        // picture, a window halfway down the display showed at the top, and every click landed above its text.
        configuration.sourceRect = part
        let density = model ? min(scale, 1280 / max(part.width, part.height)) : scale
        configuration.width = max(1, Int((part.width * density).rounded()))
        configuration.height = max(1, Int((part.height * density).rounded()))
        configuration.showsCursor = false
        // The menu bar is see-through: grey keeps its text readable whether the wallpaper makes it black or white.
        configuration.backgroundColor = grey
        return try await ScreenPicture.take(filter, configuration)
    }

    static func capture() async throws -> Framebuffer { try frame(of: try await picture()) }

    /// Notes composites its translucent sidebar differently for a short sourceRect, even in a still window.
    /// Vision also reads its trash icon as an extra letter on a crop. Keep both capture and OCR bounds
    /// unchanged between looks, including when the only change is the insertion point in the editor.
    private static var keepPictureBounds: Bool {
        strict && NSRunningApplication(processIdentifier: expected)?.bundleIdentifier == "com.apple.Notes"
    }

    /// A part of what the last picture showed, as it is now.
    private static func capture(only area: Framebuffer.Rect) async throws -> Framebuffer {
        guard let looked else { throw VNCTransportError("cannot read the screen") }
        let part = CGRect(x: Double(area.x) / scale, y: Double(area.y) / scale, width: Double(area.width) / scale,
                          height: Double(area.height) / scale)
        return try frame(of: try await picture(looked, of: part.offsetBy(dx: inset.x, dy: inset.y)))
    }

    nonisolated static func frame(of image: CGImage) throws -> Framebuffer {
        var pixels = [UInt32](repeating: 0, count: image.width * image.height)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { throw VNCTransportError("cannot read the screen") }
        var frame = Framebuffer(width: image.width, height: image.height)
        frame.putImage(x: 0, y: 0, width: image.width, height: image.height, pixels: pixels)
        return frame
    }

    /// For the agent's drawing: where each text is, in screen points. Looks only; sends nothing.
    private static func find(_ queries: [String], in app: String) async throws -> Int32 {
        try checkAllowed(looks: true)
        expected = frontmost()
        guard expected != 0, name(of: expected).caseInsensitiveCompare(app) == .orderedSame else {
            throw VNCTransportError("\(app) is no longer in front")
        }
        let lines = try await WrangleVNC.recognizeText(try await capture())
        try checkFront()
        print(DrawLocate.report(display: CGRect(origin: origin, size: displaySize),
                                found: queries.map { DrawLocate.find($0, in: lines, scale: scale, origin: origin) },
                                lines: lines, scale: scale, origin: origin))
        return 0
    }

    // Only for the broker. Do not mix routing metadata with stdout (which may include page text).
    private static func pictureSource() -> [String] {
        let pid = frontmost()
        let running = NSRunningApplication(processIdentifier: pid)
        let host = readFrontSite(pid: pid)
        guard pid != 0, pid == frontmost() else { return ["", "", ""] }
        return [running?.localizedName ?? "", running?.bundleIdentifier ?? "", host]
    }

    private static func save(to path: String) async throws {
        if pinned { try checkFront() }
        SystemDialogs.end()
        let model = pinned && ProcessInfo.processInfo.environment["WRANGLE_AGENT_SHOT"] == path
        let filter = try look(at: try await Shareable.now().content).filter
        let box = model ? AgentPicture.result(display: display, front: SystemDialogs.shown?.bounds
                                                   ?? AgentPicture.shown(ownWindows(of: expected), focused: focusedFrame(of: expected)),
                                               menus: menuWindows().map(\.box)) : display
        let routed = model && ProcessInfo.processInfo.environment["WRANGLE_AGENT_SOURCES"] == "1"
        let before = routed ? pictureSource() : []
        let image = try await picture(filter, of: box.offsetBy(dx: -origin.x, dy: -origin.y), model: model)
        let after = routed ? pictureSource() : []
        if pinned { try checkFront() }
        // Encoding and the search for icon names use the same picture, but neither needs to wait for the other.
        async let saved: Void = WrangleVNC.writeImage(image: image, to: path)
        let icons = await iconNames()
        let last = routed ? pictureSource() : []
        try await saved
        if routed {
            let sources = try JSONEncoder().encode([before, after, last])
            let file = try FileHandle(forWritingTo: URL(fileURLWithPath: path + ".sources"))
            defer { try? file.close() }
            try file.seekToEnd()
            try file.write(contentsOf: sources + Data([10]))
        }
        let region = model ? " in " + DrawLocate.region(box) : ""
        print("shot \(path) \(image.width)x\(image.height)\(region)")
        print(DrawLocate.displayLine(display))
        if let icons { print(icons) }
    }

    private static func iconNames() async -> String? {
        // Only for the agent, whose app in front has passed its guard. With a system's dialog up only that counts.
        guard pinned, SystemDialogs.shown == nil else { return nil }
        limitAccessibility()
        let app = AXUIElementCreateApplication(expected)
        wake(app)
        // All of it together: the step is done, and this only adds to what is known. Safari and Chromium build a page's
        // tree once it is asked for.
        let deadline = Date().addingTimeInterval(1)
        limitAccessibility(to: 0.25)
        defer { limitAccessibility(to: nil) }
        var icons = NamedElements.wordless(in: app, display: display, budget: 0.5)
        while !icons.ready, deadline.timeIntervalSinceNow > 0.3 {
            try? await pause(0.2)
            icons = NamedElements.wordless(in: app, display: display, budget: min(0.5, deadline.timeIntervalSinceNow))
        }
        // The step was done and its picture taken, so this is no reason to fail.
        return (try? checkFront()) != nil ? NamedTree.wordlessLine(icons.found) : nil
    }
}
