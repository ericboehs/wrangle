import Foundation

/// The answer to `wrangle __device`. A Mac sentence has no answer (exit 0). No other exit may fall through.
public struct DeviceReply: Decodable, Equatable, Sendable {
    public let message: String
    public let waiting, mac: Bool
    var request: String?
    // Only a reused refusal keeps the original deadline; a fresh Ruby answer starts its own.
    var continuation = false
    private enum CodingKeys: CodingKey { case message, waiting, mac, request }

    static let failure = Self(message: "Couldn’t check the device; nothing was sent.", waiting: false, mac: false)

    public static func read(_ output: String, status: Int32, expecting: Bool) -> Self? {
        if status == 0, output.isEmpty, !expecting { return nil }
        if status == 12, let result = try? JSONDecoder().decode(Self.self, from: Data(output.utf8)) { return result }
        return failure
    }

    private enum Stage: Sendable { case ready(Process), result(String, Int32) }

    /// One deadline for the seal, launch, exit and pipe. Only this loop can launch a checked child.
    public static func check(expecting: Bool = false, ready: @escaping @Sendable () async throws -> Process) async -> Self? {
        let deadline = ContinuousClock.now + .milliseconds(1500)
        let (events, sender) = AsyncStream<Stage>.makeStream()
        let preparation = Task {
            do { sender.yield(.ready(try await ready())) } catch { sender.finish() }
        }
        let timeout = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            sender.finish()
        }
        defer { timeout.cancel(); preparation.cancel() }
        var running: Process?
        for await event in events {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
            switch event {
            case let .ready(child):
                let pipe = Pipe()
                child.standardOutput = pipe
                child.standardError = pipe
                child.standardInput = FileHandle.nullDevice
                do { try child.run() } catch { return failure }
                running = child
                Task.detached {
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    child.waitUntilExit()
                    let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    sender.yield(.result(output, child.terminationStatus))
                    sender.finish()
                }
            case let .result(output, status): return read(output, status: status, expecting: expecting)
            }
        }
        if let child = running, child.isRunning { kill(child.processIdentifier, SIGKILL) }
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
        let rest = words.replacingOccurrences(of: Session.leadingFillers, with: "", options: .regularExpression)
        return rest.hasPrefix("and ") || rest.hasPrefix("then ") || rest.hasPrefix("also ")
    }

    /// "Wait, don't do that" and "actually, no" are for whatever works now, never the rest of a phone request.
    private func corrects(_ words: String) -> Bool {
        let softeners = #"^(?:(?:um|uh|oh|and|then|but|wait|please|actually|sorry|okay|ok) )+"#
        let rest = words.replacingOccurrences(of: Session.leadingFillers, with: "", options: .regularExpression)
            .replacingOccurrences(of: softeners, with: "", options: .regularExpression)
        return rest.range(of: #"^(?:no|not|don t|dont|do not|never ?mind)\b"#, options: .regularExpression) != nil
    }

    func might(_ text: String) -> Bool {
        waiting || label != nil || mentionsDevice(text) || (last != nil && continues(Heard.words(text)))
    }

    public func query(_ sentence: Heard, in session: Session) -> Query? {
        guard might(sentence.text) else { return nil }
        let words = sentence.words
        let running = session.holdsEscape
        let agent = session.agentInvolved
        guard !Session.isStopListening(words), !(running ? Session.stops(words) : Session.isStop(words)),
              !(agent ? Session.holdsAgent(words) : Session.isWait(words)),
              !Session.isYes(words), !Session.isNo(words), !Session.filler(words)
        else { return nil }

        let answering = session.question != nil || session.asked || agent
        let held = sentence.speech < until && !corrects(words) && (continues(words) || waiting)
        let fallback = held ? last.map { DeviceReply(message: $0.message, waiting: false, mac: false, continuation: true) } : nil
        if let miniUntil, sentence.speech < miniUntil, !answering {
            return .check([clean(sentence.text), "On my iPhone mini"])
        }
        // Reuse Ruby's refusal for a continuation. A new address (including the Mac) takes precedence.
        if mentionsDevice(sentence.text) { return .check([clean(sentence.text)], fallback: fallback) }
        return fallback.map(Query.refuse)
    }

    mutating func received(_ reply: DeviceReply?, for sentence: Heard, agent: Bool) {
        if reply == nil {
            let words = sentence.words
            if Session.filler(words) || (agent ? Session.holdsAgent(words) : Session.isWait(words)) { return }
        }
        last = nil
        guard let reply else { return }
        if reply.mac { miniUntil = nil; return }
        if miniUntil != nil { connected(at: sentence.ended) }
        last = reply
        if !reply.continuation { until = sentence.ended + .seconds(5) }
    }
}
