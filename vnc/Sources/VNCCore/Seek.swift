import Foundation

/// YouTube's seek control moves five seconds per accessibility increment, including while paused.
public struct Seek: Sendable {
    public static func choose(_ offers: [Playback]) -> Int? {
        if offers.count == 1 { return 0 }
        return offers.contains(.pause) ? Playback.choose(.pause, among: offers) : nil
    }

    public let start, end, target: Double
    public let seconds: Int
    public let steps: Int

    public init(seconds: Int, start: Double, end: Double) {
        self.start = start
        self.end = end
        self.seconds = Int((Double(seconds) / 5).rounded()) * 5
        target = max(0, min(end, start + Double(self.seconds)))
        steps = Int(ceil(abs(target - start) / 5))
    }

    public func atLimit(_ position: Double) -> Bool {
        seconds > 0 ? position >= end : position <= 0
    }

    public func confirmed(_ position: Double, elapsed: Double) -> Bool {
        guard seconds > 0 ? position > start : position < start else { return false }
        return abs(position - target) <= 5 + elapsed
    }

    public func report(_ position: Double) -> String {
        let limit = target == 0 ? " (limited by start)" : target == end ? " (limited by end)" : ""
        let direction = seconds < 0 ? "back" : "forward"
        return "YouTube: \(direction) \(Int(abs(target - start).rounded())) seconds\(limit), \(Int(start)) → \(Int(position))s"
    }
}
