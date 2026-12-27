import Foundation

/// YouTube's accessibility actions move five seconds. Never rebase a request on a later reading.
public struct Seek: Sendable {
    public static func choose(_ offers: [Playback]) -> Int? {
        if offers.count == 1 { return 0 }
        return offers.contains(.pause) ? Playback.choose(.pause, among: offers) : nil
    }

    public let start, end, target: Double
    public let seconds: Int
    public var steps: Int { Int(ceil(abs(target - start) / 5)) }
    public var budget: Duration { steps <= 24 ? .seconds(3) : .seconds(6) }
    public var feasible: Bool { steps <= 60 }

    public init(seconds: Int, start: Double, end: Double, absolute: Bool = false) {
        self.start = start
        self.end = end
        let delta = absolute ? Double(seconds) - start : (Double(seconds) / 5).rounded() * 5
        self.seconds = Int(delta)
        target = max(0, min(end, start + delta))
    }

    public func burst(from position: Double) -> Int {
        if reached(position) { return 0 }
        return min(2, max(1, Int(abs(target - position) / 5)))
    }

    public func reached(_ position: Double) -> Bool {
        if target == 0 || target == end { return position == target }
        return abs(position - target) <= 2.5
    }

    public func report(_ position: Double) -> String {
        let limit = target == 0 ? " (limited by start)" : target == end ? " (limited by end)" : ""
        let direction = seconds < 0 ? "back" : "forward"
        return "YouTube: \(direction) \(Int(abs(position - start).rounded())) seconds\(limit), \(Int(start)) → \(Int(position))s"
    }
}
