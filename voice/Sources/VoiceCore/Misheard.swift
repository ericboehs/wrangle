import Foundation

/// A request that no local command understands, and that may be “click NAME” with its verb written as another word:
/// “Collect Study Bible”. Only a guess, cheap enough to make about every such request: the app then looks once whether a
/// control has that very name, and the Mac tool decides whether the verb sounds like “click” (SoundMatch.soundsLikeClick)
/// and presses it, or does nothing.
public struct Misheard: Equatable, Sendable {
    public let heard, name: String
    public let plan: Plan
    private let app: String
    private let messages: Bool

    /// Nil when it cannot be one, or the app's names may not be read. Never for something risky, which has to be said.
    public init?(_ request: String, app: String, bundle: String) {
        let parts = SpecialName.good(request).map { ["good", $0] } ?? request.split(maxSplits: 1, whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 2, Self.mayBeClick(parts[0]) || SpecialName.good(request) != nil, let name = ScreenNames.usable(parts[1]), name == parts[1],
            !Risk.mentions(name), ScreenNames.mayRead(app: app, bundle: bundle),
            let batch = try? Self.encoder.encode([["action": "click", "says": name]]),
            let plan = try? Plan(request: "click \"\(name)\"", batch: String(decoding: batch, as: UTF8.self), app: app, bundle: bundle),
            !plan.risky, !plan.pastes
        else { return nil }
        heard = request
        self.name = name
        self.plan = plan
        self.app = app
        messages = ScreenNames.hasMessages(app: app, bundle: bundle)
    }

    /// The same every time, as a request said again is known by it.
    private static let encoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }()

    /// Common requests of their own, so that nothing is started for them. The Mac tool has the whole list.
    static let meant: Set<String> = ["select", "close", "check", "quit", "pick", "look", "clear", "like", "lock", "link"]

    /// One word with a k and an l, w or r in it, as all that sound like “click” have.
    static func mayBeClick(_ word: String) -> Bool {
        let word = word.lowercased()
        return !meant.contains(word) && (3...9).contains(word.count) && word.allSatisfy(\.isLetter) && word.contains { "ckq".contains($0) }
            && word.contains { "lrwq".contains($0) }
    }

    /// Whether one of the names on the screen is this one, whole.
    public func isAmong(_ names: [String]) -> Bool {
        let wanted = Heard.words(name)
        return names.contains { Heard.words($0) == wanted }
    }

    /// For `wrangle do`. In quotes, so that nothing in the name is read as a command.
    public var arguments: [String] {
        [plan.request, "--app", app, "--require-front"] + (messages ? ["--no-groups"] : []) + ["--misheard", heard]
    }
}
