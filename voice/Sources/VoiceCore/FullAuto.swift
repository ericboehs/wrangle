/// Every question is answered yes, without asking, until the user turns it off, quits the app, or an hour passes
/// without a request. Only the user's own sentence or the menu turns it on. What is never allowed stays refused:
/// those steps don't ask, they fail.
public struct FullAuto: Equatable, Sendable {
    public static let lasts = Duration.seconds(3600)
    private var until: ContinuousClock.Instant?

    public init() {}

    public func isOn(now: ContinuousClock.Instant = .now) -> Bool { until.map { now < $0 } ?? false }

    public mutating func set(_ on: Bool, now: ContinuousClock.Instant = .now) { until = on ? now + Self.lasts : nil }

    /// A request keeps it on, but never brings it back.
    public mutating func used(now: ContinuousClock.Instant = .now) { if isOn(now: now) { set(true, now: now) } }

    /// On, off, or nil when the whole sentence is something else.
    public static func command(_ text: String) -> Bool? {
        let words = Heard.words(text).split(separator: " ").filter { $0 != "please" && $0 != "mode" }.joined(separator: " ")
        switch words {
        case "full auto", "full auto on", "turn on full auto", "turn full auto on", "start full auto", "use full auto",
             "go full auto", "stop asking me", "stop asking me for permission", "don t ask me anymore": return true
        case "ask me again", "start asking me again": return false
        // Off must never fail over a misheard word: "off" is often written "of".
        default: return ends(words) ? false : nil
        }
    }

    private static func ends(_ words: String) -> Bool {
        words.wholeMatch(of: /(?:(?:ok|okay|now|and) )?(?:(?:turn (?:off|of)|switch (?:off|of)|stop|end|exit|quit|disable|leave|no) (?:the )?(?:full|fool) ?auto|(?:turn |switch )?(?:the )?(?:full|fool) ?auto (?:off|of|stop|over))(?: now)?/) != nil
    }

    /// Forgetting everything saved, and saving a card he is to read first, are about Wrangle itself, not a step of a task.
    static func answers(_ ask: Ask) -> Bool {
        switch ask {
        case .agent, .plan, .waive, .offer, .desk: true
        case .save, .forgetEverything: false
        }
    }
}

extension Session {
    /// Full auto's yes. Nothing while the user speaks, has paused the agent or is on a call: that may be "stop".
    public mutating func approveAutomatically() -> [Effect] {
        guard case let .question(ask, _, _, work) = phase, FullAuto.answers(ask), free else { return [] }
        return resolve(ask, yes: true, work: work)
    }

    /// A sentence that was a setting of the app: neither an answer nor a correction. Only the hold for it ends.
    public mutating func tookSetting(now: ContinuousClock.Instant = .now) -> [Effect] {
        heardSetting(now)
    }
}
