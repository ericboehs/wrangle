import AppKit
import Carbon.HIToolbox
import CryptoKit
import VNCCore

/// One terminal session of the front terminal app. The visible text is the screen; the input line
/// is what this run typed since the last Return, tracked in Ruby and bound here by window, session,
/// program and the line itself, never by the whole scrollback.
@MainActor
extension ThisMac {
    private struct Job {
        let pid, parent, group, foreground, tty, program: String

        init?(_ line: Substring) {
            let fields = line.split(separator: " ", maxSplits: 5).map(String.init)
            guard fields.count == 6, fields[4].hasPrefix("tty") else { return nil }
            (pid, parent, group, foreground, tty) = (fields[0], fields[1], fields[2], fields[3], fields[4])
            program = URL(fileURLWithPath: fields[5].trimmingCharacters(in: .whitespaces)).lastPathComponent
                .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        }
    }

    private struct Session {
        let tty, pid, parent, program: String
    }

    private static let shells: Set<String> = ["zsh", "bash", "sh", "dash", "ksh", "fish"]

    private static func jobs() -> [Job] {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,ppid=,pgid=,tpgid=,tty=,comm="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        guard (try? ps.run()) != nil else { return [] }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        guard ps.terminationStatus == 0 else { return [] }
        return String(decoding: output, as: UTF8.self).split(separator: "\n").compactMap(Job.init)
    }

    private static func atime(_ tty: String) -> Double {
        var st = stat()
        guard stat("/dev/\(tty)", &st) == 0 else { return 0 }
        return Double(st.st_atimespec.tv_sec) + Double(st.st_atimespec.tv_nsec) / 1_000_000_000
    }

    /// Every tty under the app, with its foreground program. Several tabs or splits have several ttys.
    private static func sessions(_ pid: pid_t) -> [Session] {
        let all = jobs()
        var descendants = Set([String(pid)])
        var grew = true
        while grew {
            grew = false
            for job in all where descendants.contains(job.parent) && descendants.insert(job.pid).inserted { grew = true }
        }
        let mine = all.filter { descendants.contains($0.pid) && $0.tty.hasPrefix("tty") }
        let ttys = Set(mine.map(\.tty))
        return ttys.compactMap { tty in
            let jobs = mine.filter { $0.tty == tty }
            let group = jobs.map(\.foreground).first { $0 != "0" && $0 != "-1" }
            let front = jobs.filter { $0.group == group }
            let leaves = front.filter { parent in !front.contains { $0.parent == parent.pid } }
            guard leaves.count == 1, leaves[0].pid == leaves[0].group else { return nil }
            let leaf = leaves[0]
            return Session(tty: tty, pid: leaf.pid, parent: leaf.parent, program: leaf.program)
        }
    }

    private static func tmuxPath() -> String? {
        ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func run(_ path: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// tmux's server is not a child of the terminal. Ask tmux which pane the client's tty is showing.
    private static func tmuxPane(_ clientTty: String) -> Session? {
        guard let tmux = tmuxPath() else { return nil }
        let clients = run(tmux, ["list-clients", "-F", "#{client_tty}"])?
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
        let tty = "/dev/\(clientTty)"
        guard clients.contains(tty) else { return nil }
        guard let line = run(tmux, ["display-message", "-p", "-c", tty,
                                     "#{pane_tty}\t#{pane_current_command}\t#{pane_pid}"])?
            .split(separator: "\n").first else { return nil }
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 3, fields[0].hasPrefix("/dev/tty") else { return nil }
        let paneTty = String(fields[0].dropFirst("/dev/".count))
        let program = URL(fileURLWithPath: fields[1]).lastPathComponent
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let panePid = fields[2].trimmingCharacters(in: .whitespaces)
        return Session(tty: paneTty, pid: panePid, parent: panePid, program: program)
    }

    private static func foregroundSession(_ pid: pid_t) -> Session? {
        let found = sessions(pid)
        guard !found.isEmpty else { return nil }
        let chosen: Session
        if found.count == 1 {
            chosen = found[0]
        } else if found.allSatisfy({ shells.contains($0.program) }) {
            chosen = found.max { atime($0.tty) < atime($1.tty) } ?? found[0]
        } else {
            chosen = found.max { atime($0.tty) < atime($1.tty) } ?? found[0]
        }
        if chosen.program == "tmux" { return tmuxPane(chosen.tty) ?? chosen }
        return chosen
    }

    private static func selectionRange(in field: AXUIElement) -> CFRange? {
        var range = CFRange()
        guard let value = axValue(attribute(field, kAXSelectedTextRangeAttribute)),
              AXValueGetValue(value, .cfRange, &range) else { return nil }
        return range
    }

    /// The terminal's visible text, from its focused text area. Ghostty puts the whole visible screen in
    /// AXValue with an empty selection; Terminal keeps the scrollback there. The insertion point is not
    /// needed and not trusted.
    private static func terminalText(_ app: AXUIElement, _ window: AXUIElement) -> (AXUIElement, String)? {
        let focused = element(attribute(app, kAXFocusedUIElementAttribute))
        if let focused, !isPassword(focused), let text = attribute(focused, kAXValueAttribute) as? String,
           !text.isEmpty {
            return (focused, text)
        }
        var queue = children(window)
        var visited = 0
        while let item = queue.popLast() {
            visited += 1
            guard visited < 500 else { break }
            if role(item) == kAXTextAreaRole, !isPassword(item),
               let text = attribute(item, kAXValueAttribute) as? String, !text.isEmpty {
                return (item, text)
            }
            queue += children(item)
        }
        return nil
    }

    private static func statusLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        // tmux's status bar: a session/window list with a clock, or a quoted host and date.
        let patterns = [
            #"^\[[^\]]+\]\s+\d+:\S+"#,
            #"^\d+:\S+\*?\s+.*\d{1,2}:\d{2}"#,
            #"^\[[^\]]+\]\s+.*\d{1,2}:\d{2}"#,
            #"^.*\d{1,2}:\d{2}\s+\d{1,2}[-/][A-Za-z]{3}"#,
        ]
        return patterns.contains { trimmed.range(of: $0, options: .regularExpression) != nil }
    }

    private static func contentLines(_ text: String) -> [String] {
        var lines = text.components(separatedBy: "\n").map { $0.replacingOccurrences(of: "\r", with: "") }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        return lines.filter { !statusLine($0) }
    }

    private static func promptLine(_ line: String) -> Bool {
        line.range(of: #"[$%#>❯➜λ»](?=\s|$)"#, options: .regularExpression) != nil
    }

    /// The line the user is editing, for binding a yes to the input line and not to clocks or output.
    private static func inputRegion(_ text: String, program: String) -> String {
        let lines = contentLines(text)
        guard let last = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return "" }
        if shells.contains(program) {
            if let prompt = lines[..<last].lastIndex(where: promptLine) {
                return lines[prompt...last].joined(separator: "\n")
            }
            return lines[last]
        }
        return lines[last]
    }

    /// Read the screen and the terminal session into the guard's private pipe. Bind even an approved
    /// Return to the same window, session, program and input line.
    static func terminalInput(_ pid: pid_t) throws -> [String: String] {
        try checkNoPassword()
        let app = AXUIElementCreateApplication(pid)
        let job = foregroundSession(pid)
        guard let window = element(attribute(app, kAXFocusedWindowAttribute)),
              frontmost() == pid, let (field, text) = terminalText(app, window) else { return [:] }
        let range = selectionRange(in: field)
        let session = "\(pid):\(CFHash(window)):\(CFHash(field)):\(job?.tty ?? "")"
        let program = job?.program ?? ""
        let input = inputRegion(text, program: program)
        let signature = "\(session):\(program):\(input)"
        let token = Data(SHA256.hash(data: Data(signature.utf8))).base64EncodedString()
        let last = text.split(separator: "\n").suffix(3).joined(separator: "\n")
        let insert = last.contains("INSERT")
        return ["token": token, "session": session, "window": "\(CFHash(window))", "field": "\(CFHash(field))",
                "tty": job?.tty ?? "", "text": text, "input": input, "row": input,
                "end": range?.length == 0 ? "yes" : "no",
                "pid": job?.pid ?? "", "parent": job?.parent ?? "", "program": program,
                "insert": insert ? "yes" : "no"]
    }
}
