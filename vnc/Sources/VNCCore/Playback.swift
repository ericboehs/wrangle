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
