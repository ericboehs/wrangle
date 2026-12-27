import Foundation

/// The name describes the action offered, not the current state.
public enum Playback: String, Sendable {
    case play, pause

    public static func offered(title: String?, description: String?) -> Playback? {
        let names = Set([title, description].compactMap { $0 }.filter { !$0.isEmpty })
        guard names.count == 1 else { return nil }
        // Safari also exposes the shortcut in parentheses on the English watch page.
        switch names.first {
        case "Play keyboard shortcut k", "Play (k)": return .play
        case "Pause keyboard shortcut k", "Pause (k)": return .pause
        default: return nil
        }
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
