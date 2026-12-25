import CoreGraphics
import CoreText
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VNCCore
import Vision

/// Where command output goes: straight to the process streams for a direct CLI call, or into
/// buffers for a session daemon request.
final class CommandOutput: @unchecked Sendable {
    var capture = false
    var stdout = ""
    var stderr = ""
    func out(_ line: String) {
        if capture { stdout += line + "\n" } else { print(line) }
    }
    func err(_ line: String) {
        if capture { stderr += line + "\n" } else { WrangleVNC.fail(line) }
    }
    func clear() {
        stdout = ""
        stderr = ""
    }
}

@main
struct WrangleVNC {
    static let output = CommandOutput()
    nonisolated(unsafe) static var commandEnvironment: [String: String]?
    // wrangle: true in the session daemon, where refreshSessionFrame already applied a fresh frame.
    nonisolated(unsafe) static var preFramed = false
    // wrangle: the session daemon's live frame-update tracker while it handles a request.
    nonisolated(unsafe) static var activeUpdates: FrameUpdates?
    nonisolated(unsafe) static var inputUpdateBaseline: Int?

    static func environmentValue(_ key: String) -> String? {
        if let value = commandEnvironment?[key] { return value }
        return ProcessInfo.processInfo.environment[key]
    }

    // wrangle: set once from --username / $WRANGLE_VNC_USERNAME before any connection opens.
    nonisolated(unsafe) static var username: String?
    // wrangle: when the current connection's login finished, for the Mac's input delay.
    nonisolated(unsafe) static var connectedAt = Date()
    // wrangle: set just before the first input event goes out; after that a failed command is
    // never retried, so a click or keystroke can't be delivered twice.
    nonisolated(unsafe) static var inputSent = false
    // wrangle: the endpoint of an Apple session this process opened, so its end can be recorded.
    nonisolated(unsafe) static var appleEndpoint: String?

    /// A Mac closes a Screen Sharing session that starts within about a second of the previous
    /// one ending (measured: 0 s gap fails, 1 s works). Each Apple session records when it ended,
    /// and the next one waits until this much time has passed.
    static let appleSessionGap: TimeInterval = 1.5

    static func sessionMarker(_ endpoint: String) -> String {
        let safe = endpoint.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        return wrangleHome() + "/vnc/last-session-" + String(safe)
    }

    static func waitForSessionGap(_ endpoint: String) async throws {
        let path = sessionMarker(endpoint)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
            let ended = attributes[.modificationDate] as? Date
        else { return }
        let remaining = appleSessionGap - Date().timeIntervalSince(ended)
        if remaining > 0 { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
    }

    static func recordSessionEnd() {
        guard let endpoint = appleEndpoint else { return }
        let path = sessionMarker(endpoint)
        let directory = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]) {
            return
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: path)
    }

    /// macOS Screen Sharing drops input sent in roughly the first 2-3 seconds of a session
    /// (measured on a macOS 26 Tart guest: 2 s dropped, 3 s delivered). Input in an Apple session
    /// therefore waits until the session is this old; $WRANGLE_VNC_INPUT_DELAY overrides it, and
    /// sets a wait for other servers too (default 0).
    static func inputDelay() -> Double {
        if let raw = environmentValue("WRANGLE_VNC_INPUT_DELAY"), let value = Double(raw) {
            return max(0, value)
        }
        return username == nil ? 0 : 3.0
    }

    static let usageText = """
        wrangle-vnc [--endpoint HOST:PORT] [--password-file PATH] [--username NAME] COMMAND ...

        A headless RFB/VNC client: screenshots come from the framebuffer, input goes as RFB
        pointer and key events. Endpoint defaults to $WRANGLE_VNC; password file to
        $WRANGLE_VNC_PASSWORD_FILE; username to $WRANGLE_VNC_USERNAME.
        Without a username the password file holds a VNC password (QEMU, Tart --vnc); a server
        offering no authentication needs none. With a username (a macOS guest's Screen Sharing)
        the file holds that account's password, the login is Apple's (RFB security 30), and a
        server that offers no authentication is refused.

        Commands:
          info                                  print "size WxH  name NAME"
          screenshot OUT.png|jpg [--region X,Y,W,H | --ref N] [--scale F]
                                                wait for a complete frame, write a PNG; a region
                                                or ref is a close-up, enlarged up to 4x for
                                                small text
          observe [--match RE] [--min-confidence F] [--shot OUT.png|jpg]
                                                OCR the framebuffer into numbered refs, save them
          click X Y | click --ref N | click --says TEXT [--button left|middle|right] [--count N]
          move X Y | move --ref N
          drag X1 Y1 X2 Y2 | drag --from-ref A --to-ref B [--steps N] [--button left]
          scroll X Y | scroll --ref N | scroll --says TEXT [--dy N] [--dx N]
                                                positive dy = down, positive dx = right
          click/scroll --says TEXT              find the visible text on the current screen with
                                                OCR (exact line first, else whole words; case and
                                                spacing ignored) and act on its middle
          type TEXT [--paste] [--paste-key COMBO]
                                                a literal \\n presses Return; text keysyms cannot
                                                type (emoji, symbols outside Latin-1) is set on the
                                                guest clipboard and pasted (default cmd+v on a macOS
                                                guest, else ctrl+v); the previous clipboard is not
                                                restored. --paste pastes the whole text. A macOS guest
                                                needs WRANGLE_VNC_CLIPBOARD_CMD (stdin -> clipboard)
                                                because Screen Sharing ignores RFB cut text.
          key COMBO                             e.g. super+return, ctrl+shift+t, Escape, F5
          steps --batch JSON [--observe] [--brief] [--match RE] [--shot OUT.png|jpg] [--settle S]
                                                run 1 to 16 click/type/key/scroll/drag steps in one
                                                command; JSON is a list of objects with action and
                                                fields (click ref|x,y|says,button,count; type text;
                                                key key; scroll ref|x,y|says,dy,dx; drag
                                                from_ref/to_ref | from_x/from_y/to_x/to_y), each
                                                with optional wait 0-5 s and expect (text the
                                                screen must then show, or the batch stops). Refs
                                                come from the last
                                                observe; before a later ref step the screen is
                                                checked there and the batch stops without sending
                                                that step if it changed. A says step reads the
                                                current screen with OCR when it runs; if several
                                                places match it takes the one new since the
                                                previous step, else stops and lists them; if none
                                                match it retries for about 2 s, then stops. One
                                                observation and shot at the end. Exit 1 when a step
                                                stopped the batch (refs and shot still returned).
          --observe on click/type/key/scroll/drag: build and print observe refs from the post-action frame in the same session
          --match RE on observe and --observe: list only refs whose text matches (case-insensitive); ref numbers are kept
          --brief on input --observe: list only refs whose text is new/changed since the previous observe plus refs
                    near the input point (capped at 40, changed first); falls back to the full list with no previous state
                    and is overridden by --match. The full state is saved either way.
          ground DESCRIPTION [--shot OUT.png|jpg] [--click] [--escalate auto|always|never]
                                                ask the local vision grounder for a point, optionally click it
          session start|stop|status             persistent session: one RFB connection behind a Unix socket

        Every input command also takes [--shot OUT.png|jpg] [--settle SECONDS] (default: until the screen is quiet).
        Coordinates are framebuffer pixels. ground reads WRANGLE_VNC_GROUNDER (OpenAI-compatible
        base URL, required), WRANGLE_VNC_GROUNDER_MODEL, optional WRANGLE_VNC_GROUNDER_KEY,
        WRANGLE_VNC_GROUNDER_WIDTH (320-4096, default 1280, never upscaled) and the escalation
        endpoint WRANGLE_VNC_GROUNDER_ESCALATE (base URL), WRANGLE_VNC_GROUNDER_ESCALATE_MODEL
        (default mlx-community/Holo4-35B-A3B-4bit), WRANGLE_VNC_GROUNDER_ESCALATE_WIDTH (default
        1600) and optional WRANGLE_VNC_GROUNDER_ESCALATE_KEY.
        --escalate auto (default) asks the escalation endpoint unless the first point lands on a
        text ref whose text matches the description (it escalates on an [icon] ref, no ref, or
        non-matching text); always asks it, never skips it.
        Exit codes: 0 ok, 1 steps batch stopped before a changed ref or unresolved says, or a
        click/scroll --says could not pick one match, 2 usage, 3 no/stale observe state,
        4 no point from grounder, 5 connect/auth/protocol.
        """

    static func main() async {
        let code: Int32
        let arguments = Array(CommandLine.arguments.dropFirst())
        do {
            do {
                code = try await run(arguments)
            } catch RFBError.closed where !inputSent {
                // wrangle: a Mac closes a session that starts the moment a previous one (which
                // streamed frames) ended. Nothing was typed or clicked yet, so the whole command
                // can safely run once more after a pause.
                recordSessionEnd()
                try await Task.sleep(nanoseconds: 3_000_000_000)
                code = try await run(arguments)
            }
        } catch let error as VNCUsageError {
            fail(error.message)
            code = 2
        } catch let error as ThisMac.NoApp {
            fail(error.description)
            // The agent has no other way to go: for it this is a wrong name.
            code = ThisMac.strict ? 2 : LocalBatch.noApp
        } catch let error as AskFirst {
            fail(error.message)
            code = 4
        } catch let error as VNCStateError {
            fail(error.description)
            code = 3
        } catch let error as RFBError {
            fail(error.description)
            code = 5
        } catch let error as VNCTransportError {
            fail(error.message)
            code = 5
        } catch {
            fail("\(error)")
            code = 5
        }
        recordSessionEnd()
        exit(code)
    }

    static func fail(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    static func run(_ arguments: [String]) async throws -> Int32 {
        var args = arguments
        var endpointString = ProcessInfo.processInfo.environment["WRANGLE_VNC"]
        var passwordPath = ProcessInfo.processInfo.environment["WRANGLE_VNC_PASSWORD_FILE"]
        var usernameValue = ProcessInfo.processInfo.environment["WRANGLE_VNC_USERNAME"]

        while let first = args.first, first.hasPrefix("-") {
            if first == "--help" || first == "-h" {
                print(usageText)
                return 0
            }
            let (name, inlineValue) = splitOption(first)
            switch name {
            case "--endpoint":
                endpointString = try takeValue(name, inlineValue, from: &args)
            case "--password-file":
                passwordPath = try takeValue(name, inlineValue, from: &args)
            case "--username":
                usernameValue = try takeValue(name, inlineValue, from: &args)
            default:
                throw VNCUsageError("unknown option \(first)")
            }
        }
        let trimmed = usernameValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        username = trimmed.isEmpty ? nil : trimmed
        guard let command = args.first else { throw VNCUsageError(usageText) }
        args.removeFirst()
        if command == "help" || command == "--help" || command == "-h" {
            print(usageText)
            return 0
        }
        if command == "__session-daemon" {
            return await runSessionDaemon(endpointString: endpointString, passwordPath: passwordPath)
        }

        if command == "this-mac" { return try await ThisMac.run(args) }

        let endpoint = try parseEndpoint(endpointString)
        let label = "\(endpoint.host):\(endpoint.port)"
        let home = wrangleHome()

        if command == "session" {
            return try await runSessionCommand(
                args, endpoint: endpoint, label: label, passwordPath: passwordPath, home: home)
        }

        // Forward to a live persistent session unless disabled; a stale socket is removed and the
        // command runs directly.
        if environmentValue("WRANGLE_VNC_SESSION") != "0" {
            let socket = VNCSession.socketPath(home: home, endpoint: label, username: username)
            if FileManager.default.fileExists(atPath: socket) {
                if VNCSession.socketIsLive(path: socket),
                    let response = forwardToSession(socketPath: socket, args: [command] + args)
                {
                    if !response.stdout.isEmpty {
                        FileHandle.standardOutput.write(Data(response.stdout.utf8))
                    }
                    if !response.stderr.isEmpty {
                        FileHandle.standardError.write(Data(response.stderr.utf8))
                    }
                    return Int32(response.exit)
                }
                try? FileManager.default.removeItem(atPath: socket)
            }
        }

        let knownCommands: Set<String> = [
            "observe", "screenshot", "click", "move", "drag", "scroll", "type", "key", "ground", "info",
            "steps"
        ]
        guard knownCommands.contains(command) else {
            throw VNCUsageError("unknown command \(command)\n\n\(usageText)")
        }
        if command == "info" {
            if !args.isEmpty { throw VNCUsageError("info takes no arguments") }
            let (client, _, server) = try await open(endpointString, passwordPath)
            defer { client.close() }
            print("size \(server.width)x\(server.height)  name \(server.name)")
            return 0
        }

        if command == "steps" { _ = try parseStepsArguments(args) }
        let password = try loadPassword(passwordPath)
        let (client, _, server) = try await open(endpoint, password)
        defer { client.close() }
        return try await executeCommand(
            command, args, client: client, server: server, label: label, home: home)
    }

    /// Runs one subcommand against an already-open connection, writing through `output` so a
    /// session daemon can capture it instead of printing to the process streams.
    static func executeCommand(
        _ command: String, _ args: [String], client: RFBClient, server: RFBClient.ServerInit,
        label: String, home: String
    ) async throws -> Int32 {
        switch command {
        case "info":
            if !args.isEmpty { throw VNCUsageError("info takes no arguments") }
            output.out("size \(server.width)x\(server.height)  name \(server.name)")
            return 0

        case "observe":
            let (positionals, options) = try parseCommand(
                args, valueFlags: ["--match", "--min-confidence", "--shot"], command: command)
            guard positionals.isEmpty else {
                throw VNCUsageError("usage: observe [--match RE] [--min-confidence F] [--shot OUT.png|jpg]")
            }
            let minConfidence: Double
            if let text = options["--min-confidence"] {
                guard let value = Double(text), value >= 0, value <= 1, value.isFinite else {
                    throw VNCUsageError("--min-confidence must be a number between 0 and 1")
                }
                minConfidence = value
            } else {
                minConfidence = 0.3
            }
            let match = try parseMatchOption(options["--match"])
            let shot = options["--shot"]
            let observeStarted = Date()
            let frame = try await freshFrame(client)
            let frameSeconds = Date().timeIntervalSince(observeStarted)
            let image = try makeCGImage(frame)
            return try await emitObserve(
                frame: frame, image: image, server: server, label: label, home: home,
                minConfidence: minConfidence, match: match, matchPattern: options["--match"], shot: shot,
                timing: (started: observeStarted, frameSeconds: frameSeconds))

        case "screenshot":
            let (positionals, options) = try parseCommand(
                args, valueFlags: ["--region", "--ref", "--scale"], command: command)
            let usage = "usage: screenshot OUT.png|jpg [--region X,Y,W,H | --ref N] [--scale F]"
            guard positionals.count == 1 else { throw VNCUsageError(usage) }
            if options["--region"] != nil && options["--ref"] != nil {
                throw VNCUsageError("screenshot takes --region or --ref, not both\n\(usage)")
            }
            let out = positionals[0]
            let region: VNCRegion? = try options["--region"].map { text in
                guard let region = VNCRegion(parsing: text) else {
                    throw VNCUsageError("--region must be X,Y,W,H")
                }
                return region
            }
            if let region, !VNCInput.regionInBounds(region, width: server.width, height: server.height) {
                throw VNCUsageError(
                    "region \(region.x),\(region.y),\(region.width),\(region.height) is outside the \(server.width)x\(server.height) framebuffer")
            }
            let requestedScale: Double? = try options["--scale"].map { text in
                guard let value = Double(text), value > 0 else {
                    throw VNCUsageError("--scale must be a positive number (1-\(Int(CloseUp.maxScale)))")
                }
                return value
            }
            let refBox: ObservedBox? = try options["--ref"].map { text in
                let ref = try VNCInput.parseInt(text, name: "--ref")
                let state = try ObserveStateStore.load(endpoint: label, home: home)
                return try RefResolver.box(for: ref, in: state, endpoint: label)
            }
            let frame = try await freshFrame(client)
            var crop: Framebuffer.Rect?
            if let region { crop = region.rect(width: frame.width, height: frame.height) }
            if let refBox {
                guard let rect = CloseUp.rect(for: refBox, width: frame.width, height: frame.height) else {
                    throw VNCUsageError("ref \(refBox.ref) is outside the \(frame.width)x\(frame.height) framebuffer")
                }
                crop = rect
            }
            guard let crop else {
                if requestedScale != nil { throw VNCUsageError("--scale needs --region or --ref\n\(usage)") }
                try writeImage(frame, to: out)
                output.out("shot \(out) \(frame.width)x\(frame.height)")
                return 0
            }
            // A close-up: the crop enlarged so small text is legible without zooming the page.
            let cropped = frame.cropped(to: crop)
            let scale = CloseUp.scale(width: cropped.width, height: cropped.height, requested: requestedScale)
            var image = try makeCGImage(cropped)
            if scale > 1 {
                image = try resizedImage(image, width: CloseUp.scaledWidth(cropped.width, scale: scale))
            }
            try writeImage(image: image, to: out)
            let what = refBox.map { "ref \($0.ref)" } ?? "region"
            output.out(
                "shot \(out) \(image.width)x\(image.height)  (close-up of \(what) at \(crop.x),\(crop.y) \(crop.width)x\(crop.height), \(String(format: "%.1f", scale))x)")
            return 0

        case "click":
            let (positionals, options) = try parseCommand(
                args, valueFlags: ["--button", "--count", "--shot", "--settle", "--ref", "--says", "--match"],
                boolFlags: ["--observe", "--brief"], command: command)
            let match = try parseMatchOption(options["--match"])
            let button = try VNCInput.button(named: options["--button"] ?? "left")
            let count = try VNCInput.parseInt(options["--count"] ?? "1", name: "--count")
            guard count >= 1 else { throw VNCUsageError("--count must be at least 1") }
            let shot = options["--shot"]
            let observe = options["--observe"] != nil
            let brief = options["--brief"] != nil
            let settle = try settleSeconds(options["--settle"])
            let target = try await resolveCommandTarget(
                kind: "click", positionals: positionals, options: options, client: client,
                server: server, label: label, home: home, shot: shot, observe: observe,
                match: match, matchPattern: options["--match"], brief: brief)
            guard case .resolved(let resolved) = target else {
                if case .stopped(let code) = target { return code }
                throw VNCUsageError("unreachable")
            }
            let (x, y) = try resolved.point(server)
            try requirePoint(x, y, server)
            try await prepareShot(client, shot, observe: observe)
            try await performClick(client, x: x, y: y, button: button, count: count)
            try await finishInput(
                client, server: server, label: label, home: home,
                shot: shot, settle: settle, observe: observe, match: match, matchPattern: options["--match"],
                brief: brief, pointer: (x, y))
            return 0

        case "move":
            let (positionals, options) = try parseCommand(
                args, valueFlags: ["--shot", "--settle", "--ref"], command: command)
            let shot = options["--shot"]
            let settle = try settleSeconds(options["--settle"])
            let resolved = try resolveTarget(
                positionals, options, label: label, home: home, kind: "move")
            let (x, y) = try resolved.point(server)
            try requirePoint(x, y, server)
            try await prepareShot(client, shot)
            try client.pointer(x: x, y: y, buttons: 0)
            try await finishInput(
                client, server: server, label: label, home: home, shot: shot, settle: settle)
            return 0

        case "drag":
            let (positionals, options) = try parseCommand(
                args, valueFlags: ["--steps", "--button", "--shot", "--settle", "--from-ref", "--to-ref", "--match"],
                boolFlags: ["--observe", "--brief"], command: command)
            let match = try parseMatchOption(options["--match"])
            let steps = try VNCInput.parseInt(options["--steps"] ?? "10", name: "--steps")
            guard steps >= 1 else { throw VNCUsageError("--steps must be at least 1") }
            let button = try VNCInput.button(named: options["--button"] ?? "left")
            let shot = options["--shot"]
            let observe = options["--observe"] != nil
            let brief = options["--brief"] != nil
            let settle = try settleSeconds(options["--settle"])
            let fromRef = options["--from-ref"]
            let toRef = options["--to-ref"]
            let start: ResolvedTarget
            let finish: ResolvedTarget
            if fromRef != nil || toRef != nil {
                guard positionals.isEmpty else {
                    throw VNCUsageError("drag takes either X1 Y1 X2 Y2 or --from-ref A --to-ref B, not both")
                }
                guard let fromRef, let toRef else {
                    throw VNCUsageError("drag needs both --from-ref and --to-ref")
                }
                let state = try ObserveStateStore.load(endpoint: label, home: home)
                let a = try VNCInput.parseInt(fromRef, name: "--from-ref")
                let b = try VNCInput.parseInt(toRef, name: "--to-ref")
                let boxA = try RefResolver.box(for: a, in: state, endpoint: label)
                let boxB = try RefResolver.box(for: b, in: state, endpoint: label)
                start = .box(boxA, state: state!)
                finish = .box(boxB, state: state!)
            } else {
                guard positionals.count == 4 else {
                    throw VNCUsageError("usage: drag X1 Y1 X2 Y2 | drag --from-ref A --to-ref B [--steps N]")
                }
                start = .fixed(
                    try VNCInput.parseInt(positionals[0], name: "X1"),
                    try VNCInput.parseInt(positionals[1], name: "Y1"))
                finish = .fixed(
                    try VNCInput.parseInt(positionals[2], name: "X2"),
                    try VNCInput.parseInt(positionals[3], name: "Y2"))
            }
            let (x1, y1) = try start.point(server)
            let (x2, y2) = try finish.point(server)
            try requirePoint(x1, y1, server)
            try requirePoint(x2, y2, server)
            try await prepareShot(client, shot, observe: observe)
            try await performDrag(
                client, x1: x1, y1: y1, x2: x2, y2: y2, steps: steps, button: button)
            try await finishInput(
                client, server: server, label: label, home: home,
                shot: shot, settle: settle, observe: observe, match: match, matchPattern: options["--match"],
                brief: brief, pointer: (x2, y2))
            return 0

        case "scroll":
            let (positionals, options) = try parseCommand(
                args, valueFlags: ["--dy", "--dx", "--shot", "--settle", "--ref", "--says", "--match"],
                boolFlags: ["--observe", "--brief"], command: command)
            let match = try parseMatchOption(options["--match"])
            let dyText = options["--dy"]
            let dxText = options["--dx"]
            let dy = try dyText.map { try VNCInput.parseInt($0, name: "--dy") } ?? (dxText == nil ? 1 : 0)
            let dx = try dxText.map { try VNCInput.parseInt($0, name: "--dx") } ?? 0
            let shot = options["--shot"]
            let observe = options["--observe"] != nil
            let brief = options["--brief"] != nil
            let settle = try settleSeconds(options["--settle"])
            let target = try await resolveCommandTarget(
                kind: "scroll", positionals: positionals, options: options, client: client,
                server: server, label: label, home: home, shot: shot, observe: observe,
                match: match, matchPattern: options["--match"], brief: brief)
            guard case .resolved(let resolved) = target else {
                if case .stopped(let code) = target { return code }
                throw VNCUsageError("unreachable")
            }
            let (x, y) = try resolved.point(server)
            try requirePoint(x, y, server)
            try await prepareShot(client, shot, observe: observe)
            try await performScroll(client, x: x, y: y, dy: dy, dx: dx)
            try await finishInput(
                client, server: server, label: label, home: home,
                shot: shot, settle: settle, observe: observe, match: match, matchPattern: options["--match"],
                brief: brief, pointer: (x, y))
            return 0

        case "type":
            let (positionals, options) = try parseCommand(
                args, valueFlags: ["--shot", "--settle", "--paste-key", "--match"],
                boolFlags: ["--observe", "--paste", "--brief"], command: command)
            guard positionals.count == 1 else {
                throw VNCUsageError("usage: type TEXT [--paste] [--paste-key COMBO]")
            }
            let match = try parseMatchOption(options["--match"])
            let (runs, pasteKey) = try parseType(
                positionals[0], paste: options["--paste"] != nil, pasteKeyCombo: options["--paste-key"])
            let shot = options["--shot"]
            let observe = options["--observe"] != nil
            let brief = options["--brief"] != nil
            let settle = try settleSeconds(options["--settle"])
            try await prepareShot(client, shot, observe: observe)
            try await performType(client, runs: runs, pasteKey: pasteKey)
            try await finishInput(
                client, server: server, label: label, home: home,
                shot: shot, settle: settle, observe: observe, match: match, matchPattern: options["--match"],
                brief: brief)
            return 0

        case "key":
            let (positionals, options) = try parseCommand(
                args, valueFlags: ["--shot", "--settle", "--match"], boolFlags: ["--observe", "--brief"],
                command: command)
            guard positionals.count == 1 else { throw VNCUsageError("usage: key COMBO") }
            let match = try parseMatchOption(options["--match"])
            let keysyms = try VNCInput.parseKeyCombo(positionals[0])
            let shot = options["--shot"]
            let observe = options["--observe"] != nil
            let brief = options["--brief"] != nil
            let settle = try settleSeconds(options["--settle"])
            try await prepareShot(client, shot, observe: observe)
            try await performKey(client, keysyms: keysyms)
            try await finishInput(
                client, server: server, label: label, home: home,
                shot: shot, settle: settle, observe: observe, match: match, matchPattern: options["--match"],
                brief: brief)
            return 0

        case "steps":
            return try await runSteps(
                args, client: client, server: server, label: label, home: home)

        case "ground":
            let request = try parseGroundArguments(args)
            let grounder = try grounderConfig()
            let escalation = try escalationConfig()
            if request.escalate == .always && escalation == nil {
                throw VNCUsageError(
                    "--escalate always needs WRANGLE_VNC_GROUNDER_ESCALATE set to an OpenAI-compatible base URL")
            }
            let configuredWidth = try grounderWidth()
            let escalateWidth = try grounderWidth(
                variable: "WRANGLE_VNC_GROUNDER_ESCALATE_WIDTH", fallback: Grounder.defaultEscalateWidth)
            let frame = try await freshFrame(client)
            let image = try makeCGImage(frame)
            let prepared = try prepareGroundImage(image, configuredWidth: configuredWidth)
            let firstReply = try await requestGroundPoint(
                description: request.description, imageDataURL: prepared.dataURL, config: grounder)
            guard let firstPoint = Grounder.parsePoint(firstReply.text) else {
                output.out(firstReply.text.isEmpty ? "(empty model reply)" : firstReply.text)
                output.err("ground: no point in model reply")
                return 4
            }
            guard let wholeScreen = Grounder.pixelPoint(
                firstPoint, width: frame.width, height: frame.height)
            else {
                throw VNCTransportError("cannot map the point onto the \(frame.width)x\(frame.height) framebuffer")
            }
            let closer = await lookCloser(
                image, at: wholeScreen, description: request.description, config: grounder)
            let firstPixels = closer.map { (x: $0.x, y: $0.y) } ?? wholeScreen
            // The same OCR + optional detector ref building observe uses, on the same framebuffer.
            let built = try await buildRefs(
                frame: frame, image: image, screenWidth: server.width, screenHeight: server.height,
                minConfidence: 0.3)
            let refs = built.boxes
            let tolerance = Double(frame.width) * RefResolver.defaultToleranceFraction
            let firstHit = RefResolver.hit(
                x: firstPixels.x, y: firstPixels.y, in: refs, tolerance: tolerance)

            var point = firstPoint
            var pixels = firstPixels
            var elapsed = firstReply.elapsed + (closer?.elapsed ?? 0)
            var answerModel = grounder.model
            var reason: String?
            var escalated = false
            var sentWidth = prepared.width

            func escalate(why: String) async {
                guard let escalation else { return }
                do {
                    // The escalation model sees more pixels (its own width), from the same frame.
                    let escalateImage =
                        escalateWidth == configuredWidth
                        ? prepared : try prepareGroundImage(image, configuredWidth: escalateWidth)
                    let reply = try await requestGroundPoint(
                        description: request.description, imageDataURL: escalateImage.dataURL,
                        config: escalation)
                    guard let escalatedPoint = Grounder.parsePoint(reply.text) else {
                        output.err("note: escalated grounder returned no point; using the first point")
                        return
                    }
                    guard let escalatedPixels = Grounder.pixelPoint(
                        escalatedPoint, width: frame.width, height: frame.height)
                    else {
                        output.err("note: escalated grounder point is off the framebuffer; using the first point")
                        return
                    }
                    point = escalatedPoint
                    pixels = escalatedPixels
                    elapsed = reply.elapsed
                    answerModel = escalation.model
                    reason = why
                    escalated = true
                    sentWidth = escalateImage.width
                } catch {
                    output.err("note: escalated grounder failed (\(error)); using the first point")
                }
            }

            switch request.escalate {
            case .always:
                await escalate(why: "--escalate always")
            case .auto:
                if escalation != nil {
                    let base = Grounder.shortModelName(grounder.model)
                    switch RefResolver.checkEscalation(hit: firstHit, description: request.description) {
                    case .noRef:
                        await escalate(why: "\(base) point hit no ref")
                    case .icon:
                        // The rejected ref's number is left out: agents clicked it instead of the answer.
                        await escalate(why: "\(base) point hit an [icon] box (unverifiable)")
                    case .textMatches(let ref, let text):
                        reason = "point hit text ref \(ref) '\(text)' matching the description"
                    case .textMismatch(_, let text):
                        await escalate(why: "\(base) point hit text '\(text)' not in the description")
                    }
                }
            case .never:
                if escalation != nil { reason = "escalation off" }
            }

            let finalHit = RefResolver.hit(x: pixels.x, y: pixels.y, in: refs, tolerance: tolerance)
            let modelX = Grounder.formatCoordinate(point.x)
            let modelY = Grounder.formatCoordinate(point.y)
            var detail = "model \(modelX),\(modelY) of 1000; width \(sentWidth)"
            if !escalated, closer != nil { detail += ", then a close-up" }
            let name = Grounder.shortModelName(answerModel)
            if escalated, let reason {
                detail += "; \(name) escalated: \(reason)"
            } else if let reason {
                detail += "; \(name): \(reason)"
            } else {
                detail += "; \(name)"
            }
            detail += "; \(String(format: "%.2f", elapsed)) s"
            output.out("point \(pixels.x),\(pixels.y)  (\(detail))")
            if let box = finalHit {
                if box.kind == .icon {
                    output.out("ref \(box.ref)  [icon]  at \(box.x),\(box.y) \(box.w)x\(box.h)")
                } else {
                    output.out("ref \(box.ref)  \"\(box.text)\"  at \(box.x),\(box.y) \(box.w)x\(box.h)")
                }
                if !request.click {
                    output.out("answer: click ref \(box.ref) (or x,y \(pixels.x),\(pixels.y))")
                }
            } else if !request.click {
                output.out("answer: click x,y \(pixels.x),\(pixels.y) (no ref at the point)")
            }
            let state = ObserveState(
                endpoint: label, width: server.width, height: server.height,
                state: FrameHash.shortHash(frame),
                timestamp: ISO8601DateFormatter().string(from: Date()), refs: refs)
            try ObserveStateStore.save(state, home: home)
            if let shot = request.shot {
                guard let rect = Grounder.cropRect(
                    pointX: pixels.x, pointY: pixels.y, width: frame.width, height: frame.height)
                else {
                    throw VNCTransportError("cannot crop the \(frame.width)x\(frame.height) framebuffer")
                }
                try writeGroundingPNG(frame, rect: rect, pointX: pixels.x, pointY: pixels.y, to: shot)
                output.out("shot \(shot)")
            }
            if request.click {
                try requirePoint(pixels.x, pixels.y, server)
                try await prepareShot(client, nil)
                try client.pointer(x: pixels.x, y: pixels.y, buttons: 0)
                try await pressButton(client, x: pixels.x, y: pixels.y, button: 1)
                try await finishInput(
                    client, server: server, label: label, home: home,
                    shot: nil, settle: 0.5)
            }
            return 0

        default:
            throw VNCUsageError("unknown command \(command)\n\n\(usageText)")
        }
    }

    /// Builds refs from a frame and prints exactly what `observe` prints, saving the observe state
    /// and writing the annotated PNG when asked. Shared by `observe` and input `--observe`.
    static func emitObserve(
        frame: Framebuffer, image: CGImage, server: RFBClient.ServerInit, label: String, home: String,
        minConfidence: Double, match: NSRegularExpression?, matchPattern: String? = nil, shot: String?,
        brief: Bool = false, pointer: (x: Int, y: Int)? = nil,
        timing: (started: Date, frameSeconds: Double)? = nil
    ) async throws -> Int32 {
        let previous = try? ObserveStateStore.load(endpoint: label, home: home)
        let built = try await buildRefs(
            frame: frame, image: image, screenWidth: server.width, screenHeight: server.height,
            minConfidence: minConfidence)
        if let timing, environmentValue("WRANGLE_VNC_TIMING") != nil {
            let total = Date().timeIntervalSince(timing.started)
            let png = built.detectorRun?.pngSeconds ?? 0
            let detector = built.detectorRun?.detectorSeconds ?? 0
            output.err(
                String(
                    format: "timing: frame %.3fs vision %.3fs png %.3fs detector %.3fs merge %.3fs total %.3fs",
                    timing.frameSeconds, built.visionSeconds, png, detector, built.mergeSeconds, total))
        }
        let numbered = built.boxes
        let hash = FrameHash.shortHash(frame)
        let effectivePointer = pointer ?? previous?.pointer
        let state = ObserveState(
            endpoint: label, width: server.width, height: server.height, state: hash,
            timestamp: ISO8601DateFormatter().string(from: Date()), refs: numbered,
            pointerX: effectivePointer?.x, pointerY: effectivePointer?.y)
        try ObserveStateStore.save(state, home: home)
        output.out("screen \(server.width)x\(server.height)  refs \(numbered.count)  state \(hash)")
        let visible: [ObservedBox]
        if let match {
            visible = numbered.filter { box in
                let range = NSRange(box.text.startIndex..., in: box.text)
                return match.firstMatch(in: box.text, range: range) != nil
            }
            output.out("refs \(visible.count) of \(numbered.count) (match \(matchPattern ?? ""))")
        } else if brief,
            let selection = BriefRefs.select(
                current: numbered, previous: previous?.refs, pointer: effectivePointer, width: server.width)
        {
            visible = selection.refs
            output.out(
                "refs \(visible.count) of \(numbered.count) (brief: \(selection.changed) changed, \(selection.near) near the input; observe or match for the rest)")
        } else {
            visible = numbered
        }
        for box in visible {
            if box.kind == .icon {
                output.out("  \(box.ref)  [icon]  at \(box.x),\(box.y) \(box.w)x\(box.h)")
            } else {
                output.out("  \(box.ref)  \"\(box.text)\"  at \(box.x),\(box.y) \(box.w)x\(box.h)")
            }
        }
        if let shot {
            try writeAnnotated(frame, boxes: numbered, to: shot)
            output.out("shot \(shot)")
        }
        return 0
    }

    // MARK: - arguments

    static func splitOption(_ option: String) -> (String, String?) {
        if let equals = option.firstIndex(of: "=") {
            return (String(option[..<equals]), String(option[option.index(after: equals)...]))
        }
        return (option, nil)
    }

    static func takeValue(_ name: String, _ inlineValue: String?, from args: inout [String]) throws -> String {
        args.removeFirst()
        if let inlineValue { return inlineValue }
        guard !args.isEmpty else { throw VNCUsageError("\(name) needs a value") }
        return args.removeFirst()
    }

    static func parseCommand(
        _ args: [String], valueFlags: Set<String>, boolFlags: Set<String> = [], command: String
    ) throws -> (positionals: [String], options: [String: String]) {
        try VNCCommandParser.parse(args, valueFlags: valueFlags, boolFlags: boolFlags, command: command)
    }

    enum EscalateMode: String {
        case auto
        case always
        case never
    }

    static func parseGroundArguments(
        _ args: [String]
    ) throws -> (description: String, shot: String?, click: Bool, escalate: EscalateMode) {
        let usage = "usage: ground DESCRIPTION [--shot OUT.png|jpg] [--click] [--escalate auto|always|never]"
        var description: String?
        var shot: String?
        var click = false
        var escalate = EscalateMode.auto
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--click" {
                click = true
                index += 1
                continue
            }
            if arg == "--shot" || arg.hasPrefix("--shot=") {
                let (name, inlineValue) = splitOption(arg)
                guard name == "--shot" else { throw VNCUsageError("unknown option \(arg) for ground") }
                if let inlineValue {
                    shot = inlineValue
                } else {
                    guard index + 1 < args.count else { throw VNCUsageError("--shot needs a value") }
                    index += 1
                    shot = args[index]
                }
                index += 1
                continue
            }
            if arg == "--escalate" || arg.hasPrefix("--escalate=") {
                let (name, inlineValue) = splitOption(arg)
                guard name == "--escalate" else { throw VNCUsageError("unknown option \(arg) for ground") }
                let value: String
                if let inlineValue {
                    value = inlineValue
                } else {
                    guard index + 1 < args.count else { throw VNCUsageError("--escalate needs a value") }
                    index += 1
                    value = args[index]
                }
                guard let mode = EscalateMode(rawValue: value) else {
                    throw VNCUsageError("--escalate must be auto, always or never, got \(value)")
                }
                escalate = mode
                index += 1
                continue
            }
            if arg.hasPrefix("-") {
                throw VNCUsageError("unknown option \(arg) for ground")
            }
            guard description == nil else {
                throw VNCUsageError(usage)
            }
            description = arg
            index += 1
        }
        guard let description, !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw VNCUsageError(usage)
        }
        return (description, shot, click, escalate)
    }

    static func parseMatchOption(_ pattern: String?) throws -> NSRegularExpression? {
        guard let pattern else { return nil }
        do {
            return try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        } catch {
            throw VNCUsageError("--match is not a valid regular expression: \(pattern)")
        }
    }

    /// Presses a chord the way a keyboard does: modifiers down a beat apart, a short hold, then
    /// release in reverse. macOS Screen Sharing missed a chord sent all at once.
    /// The gap between input events. QEMU hands them to virtual devices with short queues and drops
    /// what does not fit ("aB9 test" arrived as "a st", and a click with no gap was never seen), so
    /// they are paced there. macOS Screen Sharing queues them itself.
    static func eventGap() -> UInt64 { username == nil ? VNCInput.keyGapNanoseconds : 0 }

    static func pause(_ nanoseconds: UInt64) async throws {
        if nanoseconds > 0 { try await Task.sleep(nanoseconds: nanoseconds) }
    }

    /// One typed character. A server that takes keysyms as physical keys (QEMU) needs Shift held for
    /// a capital or a shifted symbol; macOS types the keysym as it is.
    static func tapKey(_ client: RFBClient, _ keysym: UInt32) async throws {
        let gap = eventGap()
        let shifted = username == nil && VNCInput.needsShift(keysym)
        if shifted {
            try client.key(Keysyms.shift, down: true)
            try await pause(gap)
        }
        try client.key(keysym, down: true)
        try await pause(gap)
        try client.key(keysym, down: false)
        try await pause(gap)
        if shifted {
            try client.key(Keysyms.shift, down: false)
            try await pause(gap)
        }
    }

    /// One press and release at a point the pointer has already been moved to.
    static func pressButton(_ client: RFBClient, x: Int, y: Int, button: UInt8) async throws {
        let gap = eventGap() * 4
        try await pause(gap)
        try client.pointer(x: x, y: y, buttons: button)
        try await pause(gap)
        try client.pointer(x: x, y: y, buttons: 0)
    }

    static func sendChord(_ client: RFBClient, keysyms: [UInt32]) async throws {
        for keysym in keysyms {
            try client.key(keysym, down: true)
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        try await Task.sleep(nanoseconds: 60_000_000)
        for keysym in keysyms.reversed() {
            try client.key(keysym, down: false)
            try await Task.sleep(nanoseconds: 30_000_000)
        }
    }

    static func defaultPasteKey() -> [UInt32] {
        username != nil ? [Keysyms.meta, 0x76] : [Keysyms.control, 0x76]
    }

    static func parseType(
        _ text: String, paste: Bool, pasteKeyCombo: String?
    ) throws -> (runs: [VNCInput.TypeRun], pasteKey: [UInt32]) {
        let runs = try VNCInput.splitTypeText(text, paste: paste, asciiOnly: username == nil)
        let pasteKey =
            try pasteKeyCombo.map { try VNCInput.parseKeyCombo($0) } ?? defaultPasteKey()
        return (runs, pasteKey)
    }

    static func performClick(
        _ client: RFBClient, x: Int, y: Int, button: UInt8, count: Int
    ) async throws {
        try client.pointer(x: x, y: y, buttons: 0)
        for _ in 0..<count {
            try await pressButton(client, x: x, y: y, button: button)
        }
    }

    static func performDrag(
        _ client: RFBClient, x1: Int, y1: Int, x2: Int, y2: Int, steps: Int, button: UInt8
    ) async throws {
        try client.pointer(x: x1, y: y1, buttons: 0)
        try await pause(eventGap() * 4)
        try client.pointer(x: x1, y: y1, buttons: button)
        for step in 1...steps {
            let x = x1 + (x2 - x1) * step / steps
            let y = y1 + (y2 - y1) * step / steps
            try client.pointer(x: x, y: y, buttons: button)
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        try client.pointer(x: x2, y: y2, buttons: 0)
    }

    static func performScroll(
        _ client: RFBClient, x: Int, y: Int, dy: Int, dx: Int
    ) async throws {
        try client.pointer(x: x, y: y, buttons: 0)
        if client.apple {
            // Apple's server takes each wheel press as one pixel, and the sideways buttons as clicks.
            guard dx == 0 else { throw VNCUsageError("a Mac guest cannot be scrolled sideways over VNC") }
            try await pause(eventGap() * 4)
            for _ in 0..<(abs(dy) * 100) {
                try client.pointer(x: x, y: y, buttons: dy > 0 ? 16 : 8)
                try client.pointer(x: x, y: y, buttons: 0)
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            return
        }
        for button in VNCInput.scrollButtons(dy: dy, dx: dx) {
            try await pressButton(client, x: x, y: y, button: button)
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    static func performType(
        _ client: RFBClient, runs: [VNCInput.TypeRun], pasteKey: [UInt32]
    ) async throws {
        for run in runs {
            switch run {
            case .keys(let keysyms):
                for keysym in keysyms { try await tapKey(client, keysym) }
            case .paste(let text):
                try await setGuestClipboard(text, client: client)
                try await Task.sleep(nanoseconds: 150_000_000)
                try await sendChord(client, keysyms: pasteKey)
            }
        }
    }

    static func performKey(_ client: RFBClient, keysyms: [UInt32]) async throws {
        try await sendChord(client, keysyms: keysyms)
    }

    /// Sets the guest clipboard for a paste run: the host hook when configured, else the RFB
    /// Extended Clipboard (UTF-8), else Latin-1 ClientCutText. A macOS Screen Sharing server
    /// supports neither RFB path (probed 2026-12-21), so it needs the hook.
    static func setGuestClipboard(_ text: String, client: RFBClient) async throws {
        if let command = environmentValue("WRANGLE_VNC_CLIPBOARD_CMD"),
            !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            try runClipboardCommand(command, text: text)
            return
        }
        if !preFramed, client.clipboardServerActions == 0 {
            // Let a server that answered SetEncodings with its caps deliver them before deciding.
            _ = try await waitForCompleteFrame(client)
        }
        if try client.clientCutTextExtended(text) { return }
        if username != nil {
            throw VNCUsageError(
                "a macOS Screen Sharing guest ignores RFB cut text; set WRANGLE_VNC_CLIPBOARD_CMD to a host command that sets the guest clipboard from stdin (for a Tart VM: tart exec -i NAME env LANG=en_US.UTF-8 pbcopy)")
        }
        let latin1 = text.unicodeScalars.allSatisfy { $0.value <= 0xFF }
        guard latin1 else {
            throw VNCUsageError(
                "the server has no Extended Clipboard (UTF-8) support, so this text cannot be set on its clipboard; set WRANGLE_VNC_CLIPBOARD_CMD")
        }
        try client.clientCutText(text)
    }

    static func runClipboardCommand(_ command: String, text: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        do {
            try process.run()
        } catch {
            throw VNCTransportError("cannot run WRANGLE_VNC_CLIPBOARD_CMD: \(error)")
        }
        let payload = Data(text.utf8)
        DispatchQueue.global().async {
            input.fileHandleForWriting.write(payload)
            try? input.fileHandleForWriting.close()
        }
        let deadline = Date().addingTimeInterval(30)
        while process.isRunning && Date() < deadline { usleep(20_000) }
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
            throw VNCTransportError("WRANGLE_VNC_CLIPBOARD_CMD timed out")
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(
                data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8
            )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw VNCTransportError(
                "WRANGLE_VNC_CLIPBOARD_CMD failed (exit \(process.terminationStatus))\(message.isEmpty ? "" : ": \(message)")")
        }
    }

    /// No --settle given: with a session the screen itself tells when it is done, else half a second.
    static let untilQuiet = -1.0

    static func settleSeconds(_ text: String?) throws -> Double {
        guard let text else { return untilQuiet }
        guard let value = Double(text), value >= 0, value.isFinite else {
            throw VNCUsageError("--settle must be a non-negative number of seconds")
        }
        return value
    }

    static func wrangleHome() -> String {
        if let home = environmentValue("WRANGLE_HOME"), !home.isEmpty { return home }
        return NSHomeDirectory() + "/.wrangle"
    }

    enum ResolvedTarget {
        case fixed(Int, Int)
        case box(ObservedBox, state: ObserveState)

        func point(_ server: RFBClient.ServerInit) throws -> (x: Int, y: Int) {
            switch self {
            case .fixed(let x, let y):
                return (x, y)
            case .box(let box, let state):
                return try RefResolver.point(
                    for: box, state: state, currentWidth: server.width, currentHeight: server.height)
            }
        }
    }

    enum CommandTarget {
        case resolved(ResolvedTarget)
        case stopped(Int32)
    }

    static func parseSaysText(_ text: String) throws -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw VNCUsageError("--says must not be empty")
        }
        return text
    }

    /// OCR text lines from a frame with the same Vision pass observe uses, without the icon
    /// detector.
    static func recognizeText(_ frame: Framebuffer) async throws -> [OCRLine] {
        let image = try makeCGImage(frame)
        return try recognizeLines(in: image).filter { $0.confidence >= 0.3 }
    }

    static func resolveSaysForCommand(
        query: String, client: RFBClient
    ) async throws -> VNCBatchRunner.SaysResolution {
        let frame = try await freshFrame(client)
        return try await VNCBatchRunner.resolveSays(
            query: query, frame: frame, previousFrame: nil,
            recognize: { frame in try await recognizeText(frame) },
            refresh: {
                preFramed
                    ? try await refreshSessionFrame(client)
                    : try await refreshAfterInput(client, quiet: 0.1, limit: 0.35)
            })
    }

    static func stopSaysCommand(
        kind: String, query: String, decision: VNCSaysDecision, frame: Framebuffer,
        server: RFBClient.ServerInit, label: String, home: String, shot: String?,
        observe: Bool, match: NSRegularExpression?, matchPattern: String?, brief: Bool
    ) async throws -> Int32 {
        switch decision {
        case .ambiguous(let matches):
            output.err(
                "\(kind) --says \(VNCBatchReport.quotedText(query)): \(matches.count) matches on the screen; say more words")
            for match in matches { output.err(VNCBatchReport.matchLine(match)) }
        case .none:
            output.err(
                "\(kind) --says \(VNCBatchReport.quotedText(query)): nothing on the screen says \(VNCBatchReport.quotedText(query))")
        case .found:
            return 0
        }
        if observe {
            let image = try makeCGImage(frame)
            _ = try await emitObserve(
                frame: frame, image: image, server: server, label: label, home: home,
                minConfidence: 0.3, match: match, matchPattern: matchPattern, shot: shot, brief: brief)
        } else if let shot {
            try writeImage(frame, to: shot)
            output.out("shot \(shot) \(frame.width)x\(frame.height)")
        }
        return 1
    }

    static func resolveCommandTarget(
        kind: String, positionals: [String], options: [String: String], client: RFBClient,
        server: RFBClient.ServerInit, label: String, home: String, shot: String?, observe: Bool,
        match: NSRegularExpression?, matchPattern: String?, brief: Bool
    ) async throws -> CommandTarget {
        guard let saysText = options["--says"] else {
            return .resolved(
                try resolveTarget(positionals, options, label: label, home: home, kind: kind))
        }
        guard positionals.isEmpty, options["--ref"] == nil else {
            throw VNCUsageError("\(kind) takes either X Y, --ref N, or --says TEXT, not both")
        }
        let query = try parseSaysText(saysText)
        let result = try await resolveSaysForCommand(query: query, client: client)
        if case .found(let found) = result.decision {
            return .resolved(.fixed(found.centerX, found.centerY))
        }
        let code = try await stopSaysCommand(
            kind: kind, query: query, decision: result.decision, frame: result.frame,
            server: server, label: label, home: home, shot: shot, observe: observe,
            match: match, matchPattern: matchPattern, brief: brief)
        return .stopped(code)
    }

    static func resolveTarget(
        _ positionals: [String], _ options: [String: String], label: String, home: String, kind: String
    ) throws -> ResolvedTarget {
        if let refText = options["--ref"] {
            guard positionals.isEmpty else {
                throw VNCUsageError("\(kind) takes either X Y or --ref N, not both")
            }
            let ref = try VNCInput.parseInt(refText, name: "--ref")
            let state = try ObserveStateStore.load(endpoint: label, home: home)
            let box = try RefResolver.box(for: ref, in: state, endpoint: label)
            return .box(box, state: state!)
        }
        guard positionals.count == 2 else {
            throw VNCUsageError("usage: \(kind) X Y | \(kind) --ref N")
        }
        return .fixed(
            try VNCInput.parseInt(positionals[0], name: "X"),
            try VNCInput.parseInt(positionals[1], name: "Y"))
    }

    static func parseEndpoint(_ text: String?) throws -> VNCEndpoint {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw VNCUsageError("no endpoint: pass --endpoint HOST:PORT or set WRANGLE_VNC")
        }
        guard let endpoint = VNCEndpoint(parsing: text) else {
            throw VNCUsageError("endpoint must be HOST:PORT, got \(text)")
        }
        return endpoint
    }

    static func loadPassword(_ path: String?) throws -> String? {
        guard let path, !path.isEmpty else { return nil }
        guard FileManager.default.fileExists(atPath: path) else {
            throw VNCUsageError("password file not found: \(path)")
        }
        guard let data = FileManager.default.contents(atPath: path),
            let text = String(data: data, encoding: .utf8)
        else {
            throw VNCUsageError("cannot read password file: \(path)")
        }
        var password = text
        while password.hasSuffix("\n") || password.hasSuffix("\r") { password.removeLast() }
        return password
    }

    // MARK: - connection

    static func open(
        _ endpointString: String?, _ passwordPath: String?
    ) async throws -> (RFBClient, TCPTransport, RFBClient.ServerInit) {
        let endpoint = try parseEndpoint(endpointString)
        let password = try loadPassword(passwordPath)
        return try await open(endpoint, password)
    }

    static func open(
        _ endpoint: VNCEndpoint, _ password: String?
    ) async throws -> (RFBClient, TCPTransport, RFBClient.ServerInit) {
        do {
            return try await openOnce(endpoint, password)
        } catch RFBError.closed {
            // wrangle: a Mac closes a login that follows the previous one too closely; one retry
            // after a pause gets through.
            try await Task.sleep(nanoseconds: 2_000_000_000)
            return try await openOnce(endpoint, password)
        }
    }

    static func openOnce(
        _ endpoint: VNCEndpoint, _ password: String?
    ) async throws -> (RFBClient, TCPTransport, RFBClient.ServerInit) {
        if username != nil {
            appleEndpoint = "\(endpoint.host):\(endpoint.port)"
            try await waitForSessionGap(appleEndpoint!)
        }
        let transport = try TCPTransport(host: endpoint.host, port: endpoint.port)
        let client: RFBClient
        if let username {
            // wrangle: a macOS guest's Screen Sharing: Apple DH with the account's login, and the
            // Mac limits, which refuse a server that offers no authentication (it could draw a fake
            // login screen to type into).
            guard let password else {
                transport.close()
                throw VNCUsageError("--username needs --password-file with that account's password")
            }
            client = RFBClient(
                transport: transport, credentials: .init(username: username, password: password), limits: .mac,
                availableMemory: nil)
        } else {
            client = RFBClient(transport: transport, vncPassword: password)
        }
        do {
            client.extendedClipboard = true
            let server = try await client.connect()
            connectedAt = Date()
            return (client, transport, server)
        } catch {
            client.close()
            throw error
        }
    }

    static func requirePoint(_ x: Int, _ y: Int, _ server: RFBClient.ServerInit) throws {
        guard VNCInput.pointInBounds(x: x, y: y, width: server.width, height: server.height) else {
            throw VNCUsageError("point \(x),\(y) is outside the \(server.width)x\(server.height) framebuffer")
        }
    }

    // MARK: - framing and input

    /// With --shot, read the initial frame before acting so the stream is drained, then wait for a
    /// fresh full frame after the input and settle.
    static func prepareShot(_ client: RFBClient, _ shot: String?, observe: Bool = false) async throws {
        if shot != nil || observe {
            if !preFramed { _ = try await waitForCompleteFrame(client) }
        }
        let remaining = inputDelay() - Date().timeIntervalSince(connectedAt)
        if remaining > 0 { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
        inputSent = true
        inputUpdateBaseline = activeUpdates?.value
    }

    static func frameAfterInput(_ client: RFBClient, settle: Double) async throws -> Framebuffer {
        if settle < 0, preFramed, let updates = activeUpdates {
            let start = Date()
            let watch = SettleWatch(baseline: inputUpdateBaseline ?? updates.value)
            var state = watch.begin(updates: updates.value)
            while !watch.done(&state, updates: updates.value, elapsed: Date().timeIntervalSince(start)) {
                try await Task.sleep(nanoseconds: 25_000_000)
                try updates.checkError()
            }
            return client.withFramebuffer { $0 }
        }
        let pause = settle < 0 ? 0.5 : settle
        if pause > 0 { try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000)) }
        return preFramed ? try await waitForSessionPostInput(client) : try await refreshAfterInput(client)
    }

    static func finishInput(
        _ client: RFBClient, server: RFBClient.ServerInit, label: String, home: String,
        shot: String?, settle: Double, observe: Bool = false,
        match: NSRegularExpression? = nil, matchPattern: String? = nil,
        brief: Bool = false, pointer: (x: Int, y: Int)? = nil
    ) async throws {
        if observe {
            let frame = try await frameAfterInput(client, settle: settle)
            let image = try makeCGImage(frame)
            _ = try await emitObserve(
                frame: frame, image: image, server: server, label: label, home: home,
                minConfidence: 0.3, match: match, matchPattern: matchPattern, shot: shot,
                brief: brief, pointer: pointer)
            return
        }
        guard let shot else {
            // Give the kernel a moment to deliver the events before the socket closes.
            try await Task.sleep(nanoseconds: 150_000_000)
            return
        }
        let frame = try await frameAfterInput(client, settle: settle)
        try writeImage(frame, to: shot)
        output.out("shot \(shot) \(frame.width)x\(frame.height)")
    }

    struct StepsArguments {
        var steps: [VNCBatchStep]
        var observe: Bool
        var brief: Bool
        var match: NSRegularExpression?
        var matchPattern: String?
        var shot: String?
        var settle: Double
        /// Say so when a click changed nothing: for `wrangle do`, whose caller sees only these lines.
        var watchClicks: Bool
    }

    static func parseStepsArguments(_ args: [String]) throws -> StepsArguments {
        let (positionals, options) = try parseCommand(
            args, valueFlags: ["--batch", "--match", "--shot", "--settle"],
            boolFlags: ["--observe", "--brief", "--watch-clicks"], command: "steps")
        guard positionals.isEmpty else {
            throw VNCUsageError(
                "usage: steps --batch JSON [--observe] [--brief] [--match RE] [--shot OUT.png|jpg] [--settle S]")
        }
        guard let batch = options["--batch"] else {
            throw VNCUsageError("steps needs --batch with a JSON list of 1 to 16 steps")
        }
        let steps = try VNCBatch.parse(batch, asciiOnly: username == nil)
        let match = try parseMatchOption(options["--match"])
        let settle = try settleSeconds(options["--settle"])
        return StepsArguments(
            steps: steps, observe: options["--observe"] != nil, brief: options["--brief"] != nil,
            match: match, matchPattern: options["--match"], shot: options["--shot"], settle: settle,
            watchClicks: options["--watch-clicks"] != nil)
    }

    static func needsPaste(_ step: VNCBatchStep) -> Bool {
        guard case .type(_, let runs) = step.action else { return false }
        return runs.contains { run in
            if case .paste = run { return true }
            return false
        }
    }

    /// Sleeps out the Mac's input delay and marks input as sent; the caller has already read the
    /// pre-batch frame, so this must not read another one.
    static func prepareBatchInput() async throws {
        let remaining = inputDelay() - Date().timeIntervalSince(connectedAt)
        if remaining > 0 { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
        inputSent = true
        inputUpdateBaseline = activeUpdates?.value
    }

    static func runSteps(
        _ args: [String], client: RFBClient, server: RFBClient.ServerInit, label: String, home: String
    ) async throws -> Int32 {
        let parsed = try parseStepsArguments(args)
        let state = try ObserveStateStore.load(endpoint: label, home: home)
        try VNCBatchValidator.validate(
            parsed.steps, state: state, width: server.width, height: server.height, endpoint: label)
        if username != nil, parsed.steps.contains(where: needsPaste),
            environmentValue("WRANGLE_VNC_CLIPBOARD_CMD")?
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
        {
            throw VNCUsageError(
                "a macOS Screen Sharing guest ignores RFB cut text; set WRANGLE_VNC_CLIPBOARD_CMD to a host command that sets the guest clipboard from stdin (for a Tart VM: tart exec -i NAME env LANG=en_US.UTF-8 pbcopy)")
        }
        let baseline = try await freshFrame(client)
        try await prepareBatchInput()
        let pasteKey = defaultPasteKey()
        let mac = username != nil
        var remark: String?
        let look = {
            preFramed
                ? try await refreshSessionFrame(client)
                : try await refreshAfterInput(client, quiet: 0.1, limit: 0.35)
        }
        let outcome = try await VNCBatchRunner.run(
            steps: parsed.steps,
            baseline: baseline,
            state: state,
            lastPointer: state?.pointer.map { VNCBatchPoint(x: $0.x, y: $0.y) },
            send: { step, targets in
                inputUpdateBaseline = activeUpdates?.value
                remark = nil
                switch step.action {
                case .click(_, let button, let count):
                    let (x, y) = (targets[0].x, targets[0].y)
                    let click = { try await performClick(client, x: x, y: y, button: button, count: count) }
                    guard parsed.watchClicks, step.expect == nil else { return try await click() }
                    try client.pointer(x: x, y: y, buttons: 0)
                    if try await ClickEffect.watch(x: x, y: y, look: look, click: click) == false {
                        remark = VNCBatchReport.nothingChanged
                    }
                case .drag:
                    try await performDrag(
                        client, x1: targets[0].x, y1: targets[0].y, x2: targets[1].x, y2: targets[1].y,
                        steps: 10, button: 1)
                case .scroll(_, let dy, let dx):
                    try await performScroll(
                        client, x: targets[0].x, y: targets[0].y, dy: dy, dx: dx)
                case .type(_, let runs):
                    try await performType(client, runs: runs, pasteKey: pasteKey)
                case .key(_, let keysyms):
                    try await performKey(client, keysyms: keysyms)
                }
            },
            refresh: {
                preFramed ? try await refreshSessionFrame(client) : try await refreshAfterInput(client)
            },
            pace: { step in
                let wait = step.wait ?? VNCBatchPacing.defaultWait(for: step, mac: mac)
                if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            },
            report: { output.out($0) },
            recognize: { frame in try await recognizeText(frame) },
            refreshQuick: look,
            remark: { remark })
        output.out(VNCBatchReport.batchLine(completed: outcome.completed, total: parsed.steps.count))
        let lastPointer = outcome.lastPointer.map { (x: $0.x, y: $0.y) }
        if outcome.stoppedAt != nil {
            let frame = outcome.finalFrame ?? baseline
            if parsed.observe {
                let image = try makeCGImage(frame)
                _ = try await emitObserve(
                    frame: frame, image: image, server: server, label: label, home: home,
                    minConfidence: 0.3, match: parsed.match, matchPattern: parsed.matchPattern,
                    shot: parsed.shot, brief: parsed.brief, pointer: lastPointer)
            } else if let shot = parsed.shot {
                try writeImage(frame, to: shot)
                output.out("shot \(shot) \(frame.width)x\(frame.height)")
            }
            return 1
        }
        if let wait = parsed.steps.last?.wait, wait > 0 {
            try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
        try await finishInput(
            client, server: server, label: label, home: home,
            shot: parsed.shot, settle: parsed.settle, observe: parsed.observe,
            match: parsed.match, matchPattern: parsed.matchPattern, brief: parsed.brief,
            pointer: lastPointer)
        return 0
    }

    /// wrangle: after input the framebuffer is already complete (prepareShot read a full frame), so
    /// it only needs the changes. macOS Screen Sharing answers with just the regions that changed,
    /// never a whole repaint, so waiting for every pixel again would never finish there. Ask for
    /// incremental updates and apply them until the screen has been quiet for `quiet` seconds
    /// (at least one update seen), or `limit` passes.
    static func refreshAfterInput(
        _ client: RFBClient, quiet: TimeInterval = 0.3, limit: TimeInterval = 3
    ) async throws -> Framebuffer {
        let size = client.withFramebuffer { ($0.width, $0.height) }
        try client.requestUpdate(x: 0, y: 0, width: size.0, height: size.1)
        let updates = UpdateCount()
        let reader = Task {
            while !Task.isCancelled {
                guard case .framebufferUpdate = try await client.readMessage() else { continue }
                updates.bump()
                try client.requestUpdate(x: 0, y: 0, width: size.0, height: size.1)
            }
        }
        let start = Date()
        var seen = 0
        var changed = Date()
        while Date().timeIntervalSince(start) < limit {
            try await Task.sleep(nanoseconds: 50_000_000)
            let now = updates.value
            if now != seen {
                seen = now
                changed = Date()
            } else if seen > 0, Date().timeIntervalSince(changed) >= quiet {
                break
            }
        }
        reader.cancel()
        // Anything but the cancellation means the connection is of no more use; the picture would be an old one.
        if case .failure(let error) = await reader.result, !(error is CancellationError) { throw error }
        return client.withFramebuffer { $0 }
    }

    /// Reads updates until every pixel of the current screen has been painted since the last clear.
    static func waitForCompleteFrame(_ client: RFBClient, timeout: TimeInterval = 20) async throws -> Framebuffer {
        client.withFramebuffer { $0.clearDirty() }
        let deadline = Date().addingTimeInterval(timeout)
        var covered: [UInt8] = []
        var coveredWidth = 0
        var coveredHeight = 0
        while true {
            if Date() > deadline {
                throw VNCTransportError("timed out waiting for a complete framebuffer")
            }
            let message = try await client.readMessage()
            guard case .framebufferUpdate = message else { continue }
            let (dirty, width, height) = client.withFramebuffer { screen -> ([Framebuffer.Rect], Int, Int) in
                let rects = screen.dirty
                screen.clearDirty()
                return (rects, screen.width, screen.height)
            }
            guard width > 0, height > 0 else { continue }
            if width != coveredWidth || height != coveredHeight || covered.isEmpty {
                coveredWidth = width
                coveredHeight = height
                covered = [UInt8](repeating: 0, count: width * height)
            }
            for rect in dirty {
                guard let clip = rect.clipped(width: width, height: height) else { continue }
                for y in clip.y..<(clip.y + clip.height) {
                    let row = y * width
                    for x in clip.x..<(clip.x + clip.width) { covered[row + x] = 1 }
                }
            }
            if !covered.contains(0) {
                return client.withFramebuffer { $0 }
            }
        }
    }

    /// The current framebuffer: in the session daemon the daemon already requested and applied a
    /// fresh update before the command; a direct CLI call reads a complete frame.
    static func freshFrame(_ client: RFBClient) async throws -> Framebuffer {
        if preFramed { return client.withFramebuffer { $0 } }
        return try await waitForCompleteFrame(client)
    }

    /// Before each session command, request an incremental update and let the daemon's continuous
    /// reader apply pending changes until the screen is quiet.
    static func refreshSessionFrame(_ client: RFBClient) async throws -> Framebuffer {
        if activeUpdates != nil {
            let size = client.withFramebuffer { ($0.width, $0.height) }
            try client.requestUpdate(x: 0, y: 0, width: size.0, height: size.1)
            return try await waitForSessionQuiet(client, quiet: 0.05, limit: 0.2)
        }
        try client.requestFullUpdate()
        return try await waitForCompleteFrame(client)
    }

    /// Waits for the screen to be quiet after an input event (at least one update since the input
    /// baseline, or a short timeout when the action changed nothing).
    static func waitForSessionPostInput(_ client: RFBClient) async throws -> Framebuffer {
        guard let updates = activeUpdates else { return try await refreshAfterInput(client) }
        let baseline = inputUpdateBaseline ?? updates.value
        let start = Date()
        var seen = updates.value
        var changed = Date()
        while Date().timeIntervalSince(start) < 1.0 {
            try await Task.sleep(nanoseconds: 25_000_000)
            try updates.checkError()
            let now = updates.value
            if now != seen {
                seen = now
                changed = Date()
            } else if now > baseline, Date().timeIntervalSince(changed) >= 0.15 {
                break
            }
        }
        return client.withFramebuffer { $0 }
    }

    /// Waits until the session daemon's update counter has been quiet for `quiet` seconds (or
    /// `limit` passes) and returns the current framebuffer.
    static func waitForSessionQuiet(
        _ client: RFBClient, quiet: TimeInterval, limit: TimeInterval
    ) async throws -> Framebuffer {
        guard let updates = activeUpdates else { return try await refreshAfterInput(client) }
        let start = Date()
        var seen = updates.value
        var changed = Date()
        while Date().timeIntervalSince(start) < limit {
            try await Task.sleep(nanoseconds: 25_000_000)
            try updates.checkError()
            let now = updates.value
            if now != seen {
                seen = now
                changed = Date()
            } else if Date().timeIntervalSince(changed) >= quiet {
                break
            }
        }
        return client.withFramebuffer { $0 }
    }

    // MARK: - Grounder

    struct GrounderConfig {
        var url: URL
        var model: String
        var key: String?
    }

    /// Grounder settings come only from the environment; the model never sees the URL or key.
    static func makeGrounderConfig(
        raw: String, modelValue: String?, keyValue: String?, variable: String, defaultModel: String
    ) throws -> GrounderConfig {
        var base = raw
        while base.hasSuffix("/") { base.removeLast() }
        let endpoint = base.hasSuffix("/chat/completions") ? base : base + "/chat/completions"
        guard let url = URL(string: endpoint), let scheme = url.scheme, !scheme.isEmpty, url.host != nil else {
            throw VNCUsageError(
                "\(variable) must be a base URL such as http://127.0.0.1:8090/v1, got \(raw)")
        }
        let modelText = modelValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyText = keyValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (modelText?.isEmpty == false ? modelText! : defaultModel)
        let key = (keyText?.isEmpty == false ? keyText : nil)
        return GrounderConfig(url: url, model: model, key: key)
    }

    static func grounderConfig() throws -> GrounderConfig {
        let env = commandEnvironment ?? ProcessInfo.processInfo.environment
        guard let raw = env["WRANGLE_VNC_GROUNDER"]?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else {
            throw VNCUsageError(
                "no grounder: set WRANGLE_VNC_GROUNDER to the grounder's OpenAI-compatible base URL (for example http://127.0.0.1:8090/v1)"
            )
        }
        return try makeGrounderConfig(
            raw: raw, modelValue: env["WRANGLE_VNC_GROUNDER_MODEL"],
            keyValue: env["WRANGLE_VNC_GROUNDER_KEY"], variable: "WRANGLE_VNC_GROUNDER",
            defaultModel: Grounder.defaultModel)
    }

    /// The optional escalation grounder (WRANGLE_VNC_GROUNDER_ESCALATE); nil when unset.
    static func escalationConfig() throws -> GrounderConfig? {
        let env = commandEnvironment ?? ProcessInfo.processInfo.environment
        guard let raw = env["WRANGLE_VNC_GROUNDER_ESCALATE"]?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else { return nil }
        return try makeGrounderConfig(
            raw: raw, modelValue: env["WRANGLE_VNC_GROUNDER_ESCALATE_MODEL"],
            keyValue: env["WRANGLE_VNC_GROUNDER_ESCALATE_KEY"],
            variable: "WRANGLE_VNC_GROUNDER_ESCALATE", defaultModel: Grounder.defaultEscalateModel)
    }

    /// WRANGLE_VNC_GROUNDER_WIDTH (default Grounder.defaultWidth) or, for the escalation,
    /// WRANGLE_VNC_GROUNDER_ESCALATE_WIDTH (default Grounder.defaultEscalateWidth): 320...4096.
    static func grounderWidth(
        variable: String = "WRANGLE_VNC_GROUNDER_WIDTH", fallback: Int = Grounder.defaultWidth
    ) throws -> Int {
        let env = commandEnvironment ?? ProcessInfo.processInfo.environment
        guard let raw = env[variable]?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else { return fallback }
        guard let value = Int(raw), Grounder.isValidWidth(value) else {
            throw VNCUsageError(
                "\(variable) must be an integer from \(Grounder.minWidth) to \(Grounder.maxWidth), got \(raw)")
        }
        return value
    }

    static func resizedImage(_ image: CGImage, width targetWidth: Int) throws -> CGImage {
        guard image.width > 0, image.height > 0, targetWidth > 0 else {
            throw VNCTransportError("cannot resize an empty image")
        }
        let width = targetWidth
        let height = max(1, Int((Double(image.height) * Double(width) / Double(image.width)).rounded()))
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw VNCTransportError("cannot create an image for resizing") }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let resized = context.makeImage() else {
            throw VNCTransportError("cannot create a resized image")
        }
        return resized
    }

    static func jpegData(_ image: CGImage, quality: Double) throws -> Data {
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw VNCTransportError("cannot encode the framebuffer as JPEG") }
        CGImageDestinationAddImage(
            destination, image,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw VNCTransportError("cannot encode the framebuffer as JPEG")
        }
        return data as Data
    }

    struct PreparedGroundImage {
        var dataURL: String
        var width: Int
    }

    /// Resize the framebuffer to the configured width (never wider than native) and JPEG-encode it
    /// once, so the base and escalation grounders get the same image.
    static func prepareGroundImage(_ image: CGImage, configuredWidth: Int) throws -> PreparedGroundImage {
        let width = Grounder.effectiveWidth(configured: configuredWidth, nativeWidth: image.width)
        let resized = try resizedImage(image, width: width)
        let jpeg = try jpegData(resized, quality: 0.85)
        return PreparedGroundImage(
            dataURL: "data:image/jpeg;base64," + jpeg.base64EncodedString(), width: width)
    }

    /// Asks again about the part of the screen around the first point. Nil (keep the first point) when this is
    /// turned off, or the model has no answer.
    static func lookCloser(
        _ image: CGImage, at point: (x: Int, y: Int), description: String, config: GrounderConfig
    ) async -> (x: Int, y: Int, elapsed: TimeInterval)? {
        guard environmentValue("WRANGLE_VNC_GROUNDER_CLOSEUP") != "0",
            let rect = Grounder.closeUpRect(pointX: point.x, pointY: point.y, width: image.width, height: image.height),
            let part = image.cropping(to: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)),
            let jpeg = try? jpegData(resizedImage(part, width: Grounder.closeUpWidth), quality: 0.85),
            let reply = try? await requestGroundPoint(
                description: description, imageDataURL: "data:image/jpeg;base64," + jpeg.base64EncodedString(),
                config: config),
            let answer = Grounder.parsePoint(reply.text),
            let inside = Grounder.pixelPoint(answer, width: rect.width, height: rect.height)
        else { return nil }
        return (rect.x + inside.x, rect.y + inside.y, reply.elapsed)
    }

    static func requestGroundPoint(
        description: String, imageDataURL: String, config: GrounderConfig
    ) async throws -> (text: String, elapsed: TimeInterval) {
        let started = Date()
        let body = Grounder.requestBody(
            model: config.model, prompt: Grounder.prompt(for: description), imageDataURL: imageDataURL)
        var request = URLRequest(url: config.url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = config.key {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw VNCTransportError("grounder request failed: \(error.localizedDescription)")
        }
        let elapsed = Date().timeIntervalSince(started)
        guard let http = response as? HTTPURLResponse else {
            throw VNCTransportError("grounder returned no HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            let detail = String(data: data, encoding: .utf8)?.prefix(300) ?? ""
            throw VNCTransportError("grounder returned HTTP \(http.statusCode): \(detail)")
        }
        return (try extractGrounderText(data), elapsed)
    }

    static func extractGrounderText(_ data: Data) throws -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw VNCTransportError("grounder returned invalid JSON")
        }
        guard let choices = json["choices"] as? [[String: Any]], let first = choices.first else {
            throw VNCTransportError("grounder reply had no choices")
        }
        if let message = first["message"] as? [String: Any] {
            if let content = message["content"] as? String {
                return content.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let parts = message["content"] as? [[String: Any]] {
                let joined = parts.compactMap { $0["text"] as? String }.joined()
                if !joined.isEmpty { return joined.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
        }
        if let text = first["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        throw VNCTransportError("grounder reply had no text")
    }

    /// The close-up crop with a red dot on the grounded point, written as a PNG.
    static func writeGroundingPNG(
        _ framebuffer: Framebuffer, rect: Framebuffer.Rect, pointX: Int, pointY: Int, to path: String
    ) throws {
        let crop = framebuffer.cropped(to: rect)
        let image = try makeCGImage(crop)
        let width = image.width, height = image.height
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw VNCTransportError("cannot create an image for \(path)") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let rx = CGFloat(pointX - rect.x)
        let ry = CGFloat(height) - CGFloat(pointY - rect.y)
        let radius = max(5.0, CGFloat(min(width, height)) * 0.015)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 0.95)
        context.fillEllipse(
            in: CGRect(x: rx - radius - 2, y: ry - radius - 2, width: (radius + 2) * 2, height: (radius + 2) * 2))
        context.setFillColor(red: 1, green: 0.1, blue: 0.1, alpha: 1)
        context.fillEllipse(
            in: CGRect(x: rx - radius, y: ry - radius, width: radius * 2, height: radius * 2))
        guard let output = context.makeImage() else {
            throw VNCTransportError("cannot create an image for \(path)")
        }
        try writeImage(image: output, to: path)
    }

    struct DetectorRun: Sendable {
        var boxes: [DetectorBox]
        var note: String?
        var pngSeconds: Double
        var detectorSeconds: Double
    }

    /// Writes the framebuffer PNG and runs the external detector on a background thread, so it can
    /// overlap Vision OCR running on the calling thread.
    static func runDetector(command: String, frame: Framebuffer) async -> DetectorRun {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let temp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("wrangle-vnc-observe-\(UUID().uuidString).png")
                defer { try? FileManager.default.removeItem(at: temp) }
                let pngStarted = Date()
                do {
                    guard FileManager.default.createFile(
                        atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600])
                    else { throw VNCTransportError("cannot create temporary PNG") }
                    try writeImage(frame, to: temp.path)
                    try? FileManager.default.setAttributes(
                        [.posixPermissions: 0o600], ofItemAtPath: temp.path)
                } catch {
                    let reason = "\(error)".split(whereSeparator: \.isNewline).joined(separator: " ")
                    continuation.resume(
                        returning: DetectorRun(
                            boxes: [],
                            note: "note: icon detector failed (\(reason)); using Vision only",
                            pngSeconds: Date().timeIntervalSince(pngStarted), detectorSeconds: 0))
                    return
                }
                let pngSeconds = Date().timeIntervalSince(pngStarted)
                let detectorStarted = Date()
                let result = IconDetector.runOrFallback(command: command, imagePath: temp.path)
                let detectorSeconds = Date().timeIntervalSince(detectorStarted)
                continuation.resume(
                    returning: DetectorRun(
                        boxes: result.boxes, note: result.note, pngSeconds: pngSeconds,
                        detectorSeconds: detectorSeconds))
            }
        }
    }

    struct BuiltRefs {
        var boxes: [ObservedBox]
        var detectorRun: DetectorRun?
        var visionSeconds: Double
        var mergeSeconds: Double
    }

    /// The OCR + optional detector ref building shared by `observe` and `ground`'s escalation
    /// check. Runs Vision OCR and the detector concurrently on the same framebuffer.
    static func buildRefs(
        frame: Framebuffer, image: CGImage, screenWidth: Int, screenHeight: Int, minConfidence: Double
    ) async throws -> BuiltRefs {
        let command = detectorCommand()
        let detectorTask: Task<DetectorRun, Never>? = command.map { command in
            Task.detached(priority: .userInitiated) {
                await runDetector(command: command, frame: frame)
            }
        }
        let visionStarted = Date()
        let lines = try recognizeLines(in: image).filter { $0.confidence >= minConfidence }
        let visionSeconds = Date().timeIntervalSince(visionStarted)
        var detectorBoxes: [DetectorBox] = []
        var detectorRun: DetectorRun?
        if let detectorTask {
            let result = await detectorTask.value
            detectorRun = result
            if let note = result.note { output.err(note) }
            detectorBoxes = result.boxes
        }
        let mergeStarted = Date()
        let numbered = ObservedText.numbered(
            HybridMerge.merge(
                lines: lines, detector: detectorBoxes,
                screenWidth: screenWidth, screenHeight: screenHeight))
        let mergeSeconds = Date().timeIntervalSince(mergeStarted)
        return BuiltRefs(
            boxes: numbered, detectorRun: detectorRun, visionSeconds: visionSeconds,
            mergeSeconds: mergeSeconds)
    }

    // MARK: - OCR

    static func detectorCommand() -> String? {
        guard let raw = environmentValue("WRANGLE_VNC_DETECTOR") else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Vision's text lines with each word's box, so the hybrid merge can label the detector boxes
    /// a line is split into.
    static func recognizeLines(in image: CGImage) throws -> [OCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            throw VNCTransportError("text recognition failed: \(error.localizedDescription)")
        }
        let width = Double(image.width), height = Double(image.height)
        var lines: [OCRLine] = []
        for observation in request.results ?? [] {
            guard let best = observation.topCandidates(1).first else { continue }
            let rawText = best.string
            let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            let confidence = (Double(best.confidence) * 100).rounded() / 100
            let box = observation.boundingBox
            var words: [OCRWord] = []
            rawText.enumerateSubstrings(
                in: rawText.startIndex..<rawText.endIndex, options: .byWords
            ) { substring, range, _, _ in
                guard let substring, !substring.isEmpty, let wordBox = try? best.boundingBox(for: range)
                else { return }
                let rect = wordBox.boundingBox
                let w = Int((rect.width * width).rounded())
                let h = Int((rect.height * height).rounded())
                guard w > 0, h > 0 else { return }
                words.append(
                    OCRWord(
                        text: substring, confidence: confidence,
                        x: Int((rect.minX * width).rounded()),
                        y: Int(((1 - rect.maxY) * height).rounded()),
                        w: w, h: h))
            }
            lines.append(
                OCRLine(
                    text: text, confidence: confidence,
                    x: Int((box.minX * width).rounded()),
                    y: Int(((1 - box.maxY) * height).rounded()),
                    w: Int((box.width * width).rounded()),
                    h: Int((box.height * height).rounded()),
                    words: words))
        }
        return lines
    }

    // MARK: - PNG

    static func makeCGImage(_ framebuffer: Framebuffer) throws -> CGImage {
        let width = framebuffer.width
        let height = framebuffer.height
        guard width > 0, height > 0 else {
            throw VNCTransportError("cannot write an empty framebuffer")
        }
        let data = framebuffer.pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else {
            throw VNCTransportError("cannot create an image")
        }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo,
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else {
            throw VNCTransportError("cannot create an image")
        }
        return image
    }

    static func writeImage(_ framebuffer: Framebuffer, to path: String) throws {
        try writeImage(image: try makeCGImage(framebuffer), to: path)
    }

    /// Writes a JPEG when the path ends in .jpg: a screen is about a third of the size, which counts when it
    /// is sent to a model with every request.
    static func writeImage(image: CGImage, to path: String) throws {
        let url = URL(fileURLWithPath: path)
        let jpeg = ["jpg", "jpeg"].contains(url.pathExtension.lowercased())
        let type = jpeg ? UTType.jpeg : UTType.png
        guard
            let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
        else {
            throw VNCTransportError("cannot write \(path)")
        }
        let options = jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.5] as CFDictionary : nil
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else {
            throw VNCTransportError("cannot write \(path)")
        }
    }

    /// Draws each ref's box and number onto the framebuffer, in the same style as `annotate.swift`
    /// (the Safari screenshots): a fixed high-contrast palette cycled by ref, a numbered badge on
    /// the box's top-left corner.
    static func writeAnnotated(_ framebuffer: Framebuffer, boxes: [ObservedBox], to path: String) throws {
        let image = try makeCGImage(framebuffer)
        let width = image.width, height = image.height
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw VNCTransportError("cannot create an image for \(path)") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        let palette: [(CGFloat, CGFloat, CGFloat)] = [
            (0.90, 0.10, 0.20), (0.00, 0.45, 0.85), (0.10, 0.60, 0.20), (0.85, 0.45, 0.00),
            (0.55, 0.20, 0.75), (0.00, 0.55, 0.55), (0.80, 0.10, 0.55), (0.35, 0.35, 0.35)
        ]
        let scale = max(1.0, Double(width) / 1400.0)
        let fontSize = CGFloat(13.0 * scale)
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        for box in boxes {
            let rect = CGRect(
                x: CGFloat(box.x), y: CGFloat(height - box.y - box.h),
                width: CGFloat(box.w), height: CGFloat(box.h))
            let (r, g, b) = palette[abs(box.ref) % palette.count]
            context.setStrokeColor(red: r, green: g, blue: b, alpha: 0.95)
            context.setLineWidth(CGFloat(2.0 * scale))
            context.stroke(rect)

            let text = NSAttributedString(
                string: String(box.ref),
                attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(
                        red: 1, green: 1, blue: 1, alpha: 1)
                ])
            let line = CTLineCreateWithAttributedString(text)
            let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
            let pad = CGFloat(3.0 * scale)
            let badgeWidth = bounds.width + pad * 2
            let badgeHeight = fontSize + pad
            var badgeX = rect.minX
            var badgeY = rect.maxY - badgeHeight
            badgeX = min(max(0, badgeX), CGFloat(width) - badgeWidth)
            badgeY = min(max(0, badgeY), CGFloat(height) - badgeHeight)
            context.setFillColor(red: r, green: g, blue: b, alpha: 0.95)
            context.fill(CGRect(x: badgeX, y: badgeY, width: badgeWidth, height: badgeHeight))
            context.textPosition = CGPoint(
                x: badgeX + pad - bounds.minX,
                y: badgeY + pad / 2 + (badgeHeight - fontSize) / 2 + 1)
            CTLineDraw(line, context)
        }
        guard let output = context.makeImage() else {
            throw VNCTransportError("cannot create an image for \(path)")
        }
        try writeImage(image: output, to: path)
    }
}

/// wrangle: the number of framebuffer updates the post-input reader has applied.
final class UpdateCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func bump() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
