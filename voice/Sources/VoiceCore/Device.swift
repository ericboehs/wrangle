import Foundation

/// The answer to `wrangle __device`. A Mac sentence has no answer (exit 0). No other exit may fall through.
public struct DeviceReply: Decodable, Equatable, Sendable {
    public let message: String
    public let waiting, mac: Bool

    public static func read(_ output: String, status: Int32, expecting: Bool) -> Self? {
        if status == 0, output.isEmpty, !expecting { return nil }
        if status == 12, let result = try? JSONDecoder().decode(Self.self, from: Data(output.utf8)) { return result }
        return Self(message: "Couldn’t check the device; nothing was sent.", waiting: false, mac: false)
    }
}

/// Only the session owns these clocks. Compare speech times, not when transcription or planning finishes.
public struct Device: Equatable, Sendable {
    private var prefix: String?
    private var until = ContinuousClock.now
    private var miniUntil: ContinuousClock.Instant?
    public var label: String? { miniUntil == nil ? nil : "📱 iPhone mini" }
    public var waiting: Bool { prefix != nil }

    /// Only after the phone service confirms a connection. A request to switch is NOT a confirmation.
    mutating func connected(at now: ContinuousClock.Instant) { miniUntil = now + .seconds(120) }

    mutating func expire(at now: ContinuousClock.Instant) {
        if let miniUntil, now >= miniUntil { self.miniUntil = nil }
        if now >= until { prefix = nil }
    }

    // Cheap superset only: Ruby alone decides whether the name is a target, a label or just text.
    private func mentionsDevice(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("phone") || lower.contains("pad") || lower.contains("mac")
    }

    func might(_ text: String) -> Bool { waiting || label != nil || mentionsDevice(text) }

    public func query(_ sentence: Heard) -> [String]? {
        let held = prefix != nil && sentence.speech < until
        let inMode = miniUntil.map { sentence.speech < $0 } ?? false
        guard held || inMode || mentionsDevice(sentence.text) else { return nil }
        let words = sentence.words
        guard !Session.isStopListening(words), !Session.isStop(words), !Session.isYes(words),
              !["no", "nope", "no thanks"].contains(words), !Session.filler(words) else { return nil }
        let text = clean(sentence.text)
        if held, let prefix { return [text, prefix] }
        if inMode { return [text, "On my iPhone mini"] }
        return [text]
    }

    mutating func received(_ reply: DeviceReply?, for sentence: Heard) {
        if reply == nil, Session.filler(sentence.words) { return }
        prefix = nil
        guard let reply else { return }
        if reply.mac { miniUntil = nil }
        if miniUntil != nil { connected(at: sentence.ended) }
        if reply.waiting {
            prefix = clean(sentence.text)
            until = sentence.ended + .seconds(5)
        }
    }
}
