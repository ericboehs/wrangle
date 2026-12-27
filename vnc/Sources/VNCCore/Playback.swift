import Foundation

/// The name describes the action offered, not the current state.
public enum Playback: String, Sendable {
    case play, pause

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
