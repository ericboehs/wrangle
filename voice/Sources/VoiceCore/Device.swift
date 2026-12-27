import Foundation

/// The answer to `wrangle __device`. A Mac sentence has no answer (exit 0). No other exit may fall through.
public struct DeviceReply: Decodable, Equatable, Sendable {
    public let message: String
    public let waiting, mac: Bool
    var request: String?

    static let failure = Self(message: "Couldn’t check the device; nothing was sent.", waiting: false, mac: false)

    public static func read(_ output: String, status: Int32, expecting: Bool) -> Self? {
        if status == 0, output.isEmpty, !expecting { return nil }
        if status == 12, let result = try? JSONDecoder().decode(Self.self, from: Data(output.utf8)) { return result }
        return failure
    }

    /// Race the complete result, not just exit: even a pipe left open can't stall later transcripts.
    public static func check(_ child: Process, expecting: Bool = false) async -> Self? {
        let pipe = Pipe()
        child.standardOutput = pipe
        child.standardError = pipe
        child.standardInput = FileHandle.nullDevice
        do { try child.run() } catch { return failure }
        let (results, sender) = AsyncStream<(String, Int32)>.makeStream()
        Task.detached {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            child.waitUntilExit()
            let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            sender.yield((output, child.terminationStatus))
            sender.finish()
        }
        let timeout = Task {
            try await Task.sleep(for: .milliseconds(1500))
            sender.finish()
        }
        defer { timeout.cancel() }
        for await (output, status) in results { return read(output, status: status, expecting: expecting) }
        if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        return failure
    }
}

/// Only the session owns these clocks. Compare speech times, not when transcription or planning finishes.
public struct Device: Equatable, Sendable {
    public enum Query: Equatable, Sendable {
        case check([String], fallback: DeviceReply? = nil)
        case refuse(DeviceReply)
    }

    private var last: DeviceReply?
    private var until = ContinuousClock.now
    private var miniUntil: ContinuousClock.Instant?
    public var label: String? { miniUntil == nil ? nil : "📱 iPhone mini" }
    public var waiting: Bool { last?.waiting == true }

    /// Only after the phone service confirms a connection. A request to switch is NOT a confirmation.
    mutating func connected(at now: ContinuousClock.Instant) { miniUntil = now + .seconds(120) }

    mutating func expire(at now: ContinuousClock.Instant) {
        if let miniUntil, now >= miniUntil { self.miniUntil = nil }
        if now >= until { last = nil }
    }

    // Cheap superset only: Ruby alone decides whether the name is a target, a label or just text.
    private func mentionsDevice(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("phone") || lower.contains("pad") || lower.contains("mac") || lower.contains("mini")
    }

    private func continues(_ words: String) -> Bool {
        words.hasPrefix("and ") || words.hasPrefix("then ") || words.hasPrefix("also ")
    }

    func might(_ text: String) -> Bool {
        waiting || label != nil || mentionsDevice(text) || (last != nil && continues(Heard.words(text)))
    }

    public func query(_ sentence: Heard, in session: Session) -> Query? {
        guard might(sentence.text) else { return nil }
        let words = sentence.words
        let running = session.holdsEscape
        let agent = session.phase == .working(.agent)
        guard !Session.isStopListening(words), !(running ? Session.stops(words) : Session.isStop(words)),
              !(agent ? Session.holdsAgent(words) : Session.isWait(words)),
              !Session.isYes(words), !Session.isNo(words), !Session.filler(words)
        else { return nil }

        let answering = session.question != nil || session.asked || agent
        let held = sentence.speech < until && (continues(words) || (waiting && !answering))
        let fallback = held ? last.map { DeviceReply(message: $0.message, waiting: false, mac: false) } : nil
        if let miniUntil, sentence.speech < miniUntil, !answering {
            return .check([clean(sentence.text), "On my iPhone mini"])
        }
        // Reuse Ruby's refusal for a continuation. A new address (including the Mac) takes precedence.
        if mentionsDevice(sentence.text) { return .check([clean(sentence.text)], fallback: fallback) }
        return fallback.map(Query.refuse)
    }

    mutating func received(_ reply: DeviceReply?, for sentence: Heard) {
        if reply == nil, Session.filler(sentence.words) { return }
        last = nil
        guard let reply else { return }
        if reply.mac { miniUntil = nil; return }
        if miniUntil != nil { connected(at: sentence.ended) }
        last = reply
        until = sentence.ended + .seconds(5)
    }
}
