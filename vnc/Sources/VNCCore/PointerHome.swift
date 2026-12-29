import Foundation

/// Where the user left the mouse while a request uses it, so that it can go back there at the end. It knows only what
/// it is told, in global points, whose y counts down from the top of the main display: other displays may be negative.
public struct PointerHome: Equatable, Sendable {
    /// Closer than this to where the mouse was put, it was not moved by the user.
    public static let slack = 4.0
    /// Marks the mouse events wrangle posts, so that PointerKeeper can tell them from the user's.
    public static let mark: Int64 = 0x7772_616E_676C_65

    public private(set) var home: CGPoint?
    /// Where the mouse was put last, and where it was just before: the event takes a moment to arrive.
    public private(set) var last: CGPoint?
    private var from: CGPoint?

    public init() {}

    /// The mouse, now at `now`, is about to be put at `point`. The place it is taken from the user is his; it is also
    /// his when he moved it since it was put somewhere.
    public mutating func put(_ point: CGPoint, now: CGPoint) {
        if last == nil || moved(now) { home = now }
        last = point
        from = now
    }

    /// The user has the mouse, at `now`.
    public mutating func taken(at now: CGPoint) {
        home = now
        last = nil
        from = nil
    }

    /// Whether the user moved it from where it was put. Once it has arrived, where it came from no longer counts.
    public mutating func movedByUser(_ now: CGPoint) -> Bool {
        if let last, Self.near(now, last) { from = nil }
        return moved(now)
    }

    /// Whether it still is where it was before it was put somewhere else.
    public func underWay(_ now: CGPoint) -> Bool {
        guard let last, let from else { return false }
        return !Self.near(now, last) && Self.near(now, from)
    }

    private func moved(_ now: CGPoint) -> Bool {
        guard let last else { return false }
        return !Self.near(now, last) && !underWay(now)
    }

    /// Where to put it back, or nil to leave it: never taken, moved by the user since, there already, or on a display
    /// that is gone.
    public func back(from now: CGPoint, displays: [CGRect]) -> CGPoint? {
        guard let home, let last, Self.near(now, last), !Self.near(now, home), displays.contains(where: { $0.contains(home) })
        else { return nil }
        return home
    }

    public static func still(_ now: CGPoint, sinceAnswer start: CGPoint, movedTo target: CGPoint?) -> Bool {
        target.map { near(now, $0) } ?? (now == start)
    }

    static func near(_ one: CGPoint, _ other: CGPoint) -> Bool { hypot(one.x - other.x, one.y - other.y) <= slack }
}
