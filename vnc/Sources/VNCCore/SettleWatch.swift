import Foundation

/// When the screen has finished reacting to an input: it changed and then stayed as it was for a moment, or it
/// did not change at all for longer, or it never stops changing.
public struct SettleWatch: Sendable {
    public static let quiet = 0.3
    /// A first update can be a button lighting up, before a slower page paints.
    public static let least = 0.5
    public static let nothing = 1.0
    public static let limit = 1.5

    public struct State: Sendable {
        var seen: Int
        var changedAt: Double
    }

    /// How many screen updates had come before the last input.
    let baseline: Int

    public init(baseline: Int) { self.baseline = baseline }

    public func begin(updates: Int) -> State { State(seen: updates, changedAt: 0) }

    public func done(_ state: inout State, updates: Int, elapsed: Double) -> Bool {
        if updates != state.seen {
            state.seen = updates
            state.changedAt = elapsed
        }
        if elapsed >= Self.limit { return true }
        return updates > baseline
            ? elapsed >= Self.least && elapsed - state.changedAt >= Self.quiet : elapsed >= Self.nothing
    }
}
