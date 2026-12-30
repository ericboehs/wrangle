import AppKit
import Carbon.HIToolbox
import CryptoKit
import VNCCore

/// Only a single, unambiguous local foreground job can establish a shell or editor. Neither the
/// window title nor a prompt printed by another program identifies the process taking input.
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

    private static func foregroundJob(_ pid: pid_t) -> Job? {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,ppid=,pgid=,tpgid=,tty=,comm="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        guard (try? ps.run()) != nil else { return nil }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        guard ps.terminationStatus == 0 else { return nil }
        let jobs = String(decoding: output, as: UTF8.self).split(separator: "\n").compactMap(Job.init)
        var descendants = Set([String(pid)])
        var grew = true
        while grew {
            grew = false
            for job in jobs where descendants.contains(job.parent) && descendants.insert(job.pid).inserted { grew = true }
        }
        let sessions = jobs.filter { descendants.contains($0.pid) && $0.tty.hasPrefix("tty") }
        let ttys = Set(sessions.map(\.tty))
        guard ttys.count == 1, let tty = ttys.first else { return nil }
        let group = sessions.filter { $0.tty == tty }.map(\.foreground).first { $0 != "0" && $0 != "-1" }
        let front = sessions.filter { $0.group == group }
        let leaves = front.filter { parent in !front.contains { $0.parent == parent.pid } }
        guard leaves.count == 1, leaves[0].pid == leaves[0].group else { return nil }
        return leaves[0]
    }

    private static func selectionRange(in field: AXUIElement) -> CFRange? {
        var range = CFRange()
        guard let value = axValue(attribute(field, kAXSelectedTextRangeAttribute)),
              AXValueGetValue(value, .cfRange, &range) else { return nil }
        return range
    }

    /// Read the insertion line, not the scrollback, into the guard's private pipe. Bind even an
    /// approved Return to the same process, window, text, selection and keyboard generation.
    static func terminalInput(_ pid: pid_t) throws -> [String: String] {
        try checkNoPassword()
        let app = AXUIElementCreateApplication(pid)
        let job = foregroundJob(pid)
        guard let window = element(attribute(app, kAXFocusedWindowAttribute)),
              let field = element(attribute(app, kAXFocusedUIElementAttribute)), !isPassword(field),
              let text = attribute(field, kAXValueAttribute) as? String,
              let range = selectionRange(in: field), range.location >= 0, range.location <= text.utf16.count,
              frontmost() == pid else { return [:] }
        let value = text as NSString
        let line = value.lineRange(for: NSRange(location: range.location, length: 0))
        let row = value.substring(with: line).trimmingCharacters(in: .newlines)
        let end = range.length == 0 && range.location == line.location + row.utf16.count
        let session = "\(pid):\(CFHash(window)):\(CFHash(field)):\(job?.tty ?? "")"
        let program = job?.program ?? ""
        let signature = "\(session):\(job?.pid ?? ""):\(program):\(range.location):\(range.length):\(text)"
        let token = Data(SHA256.hash(data: Data(signature.utf8))).base64EncodedString()
        let last = text.split(separator: "\n").last ?? ""
        let insert = last.contains("INSERT")
        return ["token": token, "session": session, "row": row, "end": end ? "yes" : "no",
                "pid": job?.pid ?? "", "parent": job?.parent ?? "", "program": program, "insert": insert ? "yes" : "no"]
    }
}
