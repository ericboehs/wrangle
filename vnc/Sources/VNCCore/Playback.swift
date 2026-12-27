import Foundation

/// The name describes the action offered, not the current state.
public enum Playback: String, Sendable {
    case play, pause

    public enum Target: String, Sendable {
        case youtube = "YouTube", spotify = "Spotify", music = "Music", either = "the music"

        public var bundle: String? {
            switch self {
            case .spotify: "com.spotify.client"
            case .music: "com.apple.Music"
            default: nil
            }
        }
    }

    public struct Candidate: Sendable {
        public let target: Target
        public let offered: Playback?
        public let focused: Bool

        public init(_ target: Target, _ offered: Playback?, focused: Bool = false) {
            self.target = target
            self.offered = offered
            self.focused = focused
        }
    }

    public enum Decision: Equatable, Sendable {
        case use(Int), missing, explain(String)
    }

    /// Input is already restricted to the requested apps. An unreadable running app is not proof of silence.
    public func decide(_ players: [Candidate], named: Bool = false) -> Decision {
        if let front = players.firstIndex(where: { $0.focused }) { return .use(front) }
        if self == .pause, let unknown = players.first(where: { $0.offered == nil }) {
            return .explain("Cannot tell whether \(unknown.target.rawValue) is playing; nothing pressed")
        }
        let choices = players.indices.filter {
            self == .pause ? players[$0].offered == .pause : named || players[$0].offered != nil
        }
        guard let first = choices.first else {
            if players.isEmpty { return .missing }
            return .explain(self == .pause ? "Nothing is playing." : "Cannot read the player controls; nothing pressed.")
        }
        if choices.count == 1 { return .use(first) }
        var names: [String] = []
        for index in choices {
            let name = players[index].target.rawValue
            if !names.contains(name) { names.append(name) }
        }
        if names.count == 1 { return .explain("Bring the \(names[0]) window you want to the front.") }
        let options = names.map { "\"\(rawValue) \($0)\"" }.joined(separator: " or ")
        return .explain("Say \(options).")
    }

    /// A plain click remains a click unless the focused window is a verified watch page.
    public static func frontClick(_ label: String?) -> Playback? {
        switch label?.lowercased() {
        case "play", "the play button", "play on youtube": .play
        case "pause", "the pause button", "pause on youtube": .pause
        default: nil
        }
    }

    /// A combined Play/Pause label does not establish state.
    public static func transport(_ label: String?) -> Playback? {
        switch label {
        case "Play": .play
        case "Pause": .pause
        default: nil
        }
    }

    /// What `offered` knows contains one of these.
    public static let searches = ["keyboard shortcut k", "(k)"]

    /// Safari gives the label, the tooltip or both. Every name has to say the same.
    public static func offered(title: String?, description: String?) -> Playback? {
        let offers = Set([title, description].compactMap { $0 }.filter { !$0.isEmpty }.map { name -> Playback? in
            switch name {
            case "Play keyboard shortcut k", "Play (k)": .play
            case "Pause keyboard shortcut k", "Pause (k)": .pause
            default: nil
            }
        })
        return offers.count == 1 ? offers.first ?? nil : nil
    }

    /// Which of the players found is meant, by what each offers. One that plays is what "pause" is about, however many
    /// others are paused; which of several to start, or of several that play to pause, nobody said. The choice may
    /// already be as wanted: then there is nothing to press.
    /// `all`: there are no others. Without that only a video that is seen to play can be meant.
    public static func choose(_ action: Playback, among offered: [Playback], all: Bool = true) -> Int? {
        guard action == .pause else { return all && offered.count == 1 ? 0 : nil }
        let playing = offered.indices.filter { offered[$0] == .pause }
        return playing.isEmpty ? (all ? offered.indices.first : nil) : playing.count == 1 ? playing[0] : nil
    }

    public static func watchPage(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
            parts.port == nil || parts.port == 443,
            ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(parts.percentEncodedHost?.lowercased()),
            parts.percentEncodedPath == "/watch" else { return false }
        let videos = parts.queryItems?.filter { $0.name == "v" }
        return videos?.count == 1 && videos?.first?.value?.isEmpty == false
    }
}
