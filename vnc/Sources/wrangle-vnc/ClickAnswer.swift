import Foundation
import Darwin

/// Descriptor 4 is the child's private report pipe. Only its parent holds stdin open.
enum ClickAnswer {
    struct Cancelled: Error {}

    static func notPressed() {
        try? FileHandle(fileDescriptor: 4, closeOnDealloc: false).write(contentsOf: Data("not pressed\n".utf8))
    }

    static func live(parent: pid_t, until deadline: ContinuousClock.Instant) throws {
        var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        guard parent > 1, getppid() == parent, ContinuousClock.now < deadline,
              poll(&input, 1, 0) == 0 else { throw Cancelled() }
    }

    static func wait(_ token: String, reasons: [String], local: Bool, parent: pid_t, until deadline: ContinuousClock.Instant) throws {
        let reportFD: Int32 = local ? STDOUT_FILENO : 4
        var info = stat()
        for fd in [STDIN_FILENO, reportFD] {
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFIFO else { throw Cancelled() }
        }
        let report = FileHandle(fileDescriptor: reportFD, closeOnDealloc: false)
        if local {
            guard reasons.isEmpty else { throw Cancelled() }
            try report.write(contentsOf: Data("Prepared \(token)\n".utf8))
        } else {
            try report.write(contentsOf: JSONSerialization.data(withJSONObject: [token, reasons] as [Any]) + Data([10]))
            // Keep the private pipe for a possible pre-press refusal.
        }
        var accepted = false
        defer { if !accepted && !local { notPressed() } }
        var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        for expected in "go \(token)\n".utf8 {
            while true {
                guard getppid() == parent, ContinuousClock.now < deadline else { throw Cancelled() }
                let ready = poll(&input, 1, 100)
                if ready == 0 { continue }
                var byte: UInt8 = 0
                guard ready == 1, input.revents == Int16(POLLIN), read(STDIN_FILENO, &byte, 1) == 1,
                      byte == expected else { throw Cancelled() }
                break
            }
        }
        try live(parent: parent, until: deadline)
        accepted = true
    }
}
