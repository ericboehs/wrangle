import AppKit
import ApplicationServices
import VoiceCore

/// The task and both anonymous pipes belong to one request, never the next one.
@MainActor
final class PreparedPlan {
    let plan: Plan
    private let window: AXUIElement

    private static func focused(_ plan: Plan) -> AXUIElement? {
        guard let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == plan.bundle else { return nil }
        var value: CFTypeRef?
        let app = AXUIElementCreateApplication(front.processIdentifier)
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    var sameWindow: Bool {
        guard let now = Self.focused(plan) else { return false }
        return CFEqual(window, now)
    }
    private let input = Pipe()
    private let output = Pipe()
    private var child: Process?
    private var starting: Task<String?, Never>?
    private let deadline: ContinuousClock.Instant
    private static var looking: Process?
    private var cancelled = false

    let preview: Task<Bool, Error>

    init?(_ plan: Plan, runner: Runner, ahead: Bool = false, check: @escaping @MainActor () async throws -> Bool) {
        guard let window = Self.focused(plan) else { return nil }
        deadline = .now + .seconds(ahead ? 4 : 60)
        self.window = window
        preview = Task { try await check() }
        self.plan = plan
        starting = Task { [weak self] in
            guard let self, let tool = runner.seal.tools["wrangle-vnc"],
                  let process = try? await runner.ready([]), !Task.isCancelled else { return nil }
            process.executableURL = URL(filePath: tool)
            process.arguments = ["this-mac", "--prepare-local", "--app", plan.app, "--require-front", "--batch", plan.batch]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = output
            if ahead, Self.looking?.isRunning == true { return nil }
            do { try process.run() } catch { return nil }
            child = process
            if ahead {
                Self.looking = process
                Task { [weak self, deadline] in
                    try? await Task.sleep(until: deadline, clock: .continuous)
                    if self?.starting != nil { self?.cancel() }
                }
            }
            return await Self.challenge(output.fileHandleForReading)
        }
    }

    private nonisolated static func challenge(_ pipe: FileHandle) async -> String? {
        await Task.detached {
            var bytes = Data()
            while bytes.count < 46 {
                guard let next = try? pipe.read(upToCount: 1), let byte = next.first else { return nil }
                if byte == 10 { break }
                bytes.append(byte)
            }
            let line = String(decoding: bytes, as: UTF8.self)
            guard line.hasPrefix("Prepared "), line.count == 45,
                  let token = UUID(uuidString: String(line.dropFirst(9))) else { return nil }
            return token.uuidString
        }.value
    }

    func cancel() {
        cancelled = true
        preview.cancel()
        starting?.cancel()
        try? input.fileHandleForWriting.close()
        if let child { App.end(child) }
    }

    /// nil is possible only before go. Never retry a missing result after writing to the pipe.
    func release(authorized: @MainActor () -> Bool = { true }) async throws -> (String, Int32)? {
        defer { cancel() }
        return try await withTaskCancellationHandler {
            let token = await starting?.value
            starting = nil
            try Task.checkCancellation()
            guard !cancelled, authorized(), ContinuousClock.now < deadline else { throw Problem("That question expired.") }
            guard let token, let child, child.isRunning else { return nil }
            try input.fileHandleForWriting.write(contentsOf: Data("go \(token)\n".utf8))
            let pipe = output.fileHandleForReading
            let result = await Task.detached {
                let data = pipe.readDataToEndOfFile()
                child.waitUntilExit()
                return (String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), child.terminationStatus)
            }.value
            try Task.checkCancellation()
            guard child.terminationReason == .exit else { throw Problem("The click was not confirmed.") }
            return result
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }
}
