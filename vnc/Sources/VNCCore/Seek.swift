import Foundation

/// YouTube's accessibility actions move five seconds. Never rebase a request on a later reading.
public struct Seek: Sendable {
    public static func choose(_ offers: [Playback]) -> Int? {
        if offers.count == 1 { return 0 }
        return offers.contains(.pause) ? Playback.choose(.pause, among: offers) : nil
    }

    public let start, end, target: Double
    public let seconds: Int
    public let limited: Bool
    public var steps: Int { Int(ceil(abs(target - start) / 5)) }
    /// One click on the slider goes first: in a paused video, five-second steps stall (measured: 21 of 24 landed by the
    /// click, 11 of 24 by steps, none of those paused).
    public var jumps: Bool { steps >= 6 }
    public var budget: Duration { .seconds(steps > 60 ? 9 : 3) + .milliseconds(steps * 45) }
    public var feasible: Bool { steps <= 240 }

    public static func tooShort(_ seconds: Int, absolute: Bool) -> Bool {
        !absolute && seconds.magnitude < 3
    }

    public func stable(position: Double, maximum: Double, playing: Bool) -> Bool {
        maximum == end && (start...start + (playing ? 2 : 0)).contains(position)
    }

    public init(seconds: Int, start: Double, end: Double, absolute: Bool = false) {
        self.start = start
        self.end = end
        let delta = absolute ? Double(seconds) - start : (Double(seconds) / 5).rounded() * 5
        self.seconds = Int(delta)
        limited = start + delta >= end || (!absolute && start + Double(seconds) >= end)
        target = max(0, limited ? end - 5 : start + delta)
    }

    public func reached(_ position: Double) -> Bool {
        if target == 0 { return position == 0 }
        return abs(position - target) <= 2.5
    }

    /// Allow the integer clock to tick while the video plays, but not an unrelated drag.
    public func explains(_ value: Double, from previous: Double, forward: Bool, playing: Bool) -> Bool {
        let expected = max(0, min(end, previous + (forward ? 5 : -5)))
        return (expected - 1...expected + (playing ? 2 : 1)).contains(value)
    }

    public func report(_ position: Double) -> String {
        let limit = limited ? " (limited by end)" : target == 0 ? " (limited by start)" : ""
        let direction = target < start ? "back" : "forward"
        return "YouTube: \(direction) \(Int(abs(position - start).rounded())) seconds\(limit), \(Int(start)) → \(Int(position))s"
    }
}
