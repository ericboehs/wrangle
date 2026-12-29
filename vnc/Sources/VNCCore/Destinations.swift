import Foundation

/// Supplied by the local planner from the agent guard's lists. Blocked apps still count toward ambiguity.
public struct Destinations: Decodable, Sendable {
    let sites: [String: String]
    let blocked, families: [String]
    public var spokenOpen: Bool?

    public var names: [NamedApp] {
        sites.map { NamedApp(name: $0.key.capitalized, path: $0.value) }
    }

    public func site(_ match: NamedApp) -> URL? {
        guard sites[match.name.lowercased()] == match.path, let url = URL(string: match.path),
            url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    public func permits(_ match: NamedApp, aliases: [NamedApp], bundle: String) -> Bool {
        let excluded = Set(blocked.map(AppNames.key))
        let file = URL(fileURLWithPath: match.path).resolvingSymlinksInPath().deletingPathExtension().lastPathComponent
        let names = [file, match.name, bundle] + aliases.filter { $0.path == match.path }.map(\.name)
        return !families.contains(where: { bundle.lowercased().hasPrefix($0) })
            && !names.contains(where: { excluded.contains(AppNames.key($0)) })
    }
}
