import Foundation

/// An app as it can be named: by its file, or by the name macOS shows for it.
public struct NamedApp: Equatable, Sendable {
    public let name: String
    public let path: String

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

/// Speech recognition writes TextEdit as "text edit". A name matches when it differs only in spaces, hyphens and
/// letter case; every letter must still be there, so a near miss never opens another app.
public enum AppNames {
    public static func key(_ name: String) -> String {
        String(String.UnicodeScalarView(name.lowercased().unicodeScalars.filter {
            !$0.properties.isWhitespace && $0.properties.generalCategory != .dashPunctuation
        }))
    }

    /// The one app meant, nil when there is none. Two different apps are refused, never chosen between.
    /// `identity` tells copies and second names of one app from different apps, and is asked only about matches.
    public static func match(_ asked: String, in apps: [NamedApp], identity: (NamedApp) -> String = { $0.path }) throws
        -> NamedApp?
    {
        let wanted = key(asked)
        guard !wanted.isEmpty else { return nil }
        var found: [(app: NamedApp, identity: String)] = []
        for app in apps where key(app.name) == wanted {
            let id = identity(app)
            if !found.contains(where: { $0.identity == id }) { found.append((app, id)) }
        }
        guard found.count < 2 else {
            let names = found.map { "\"\($0.app.name)\" (\($0.app.path))" }.joined(separator: " or ")
            throw VNCUsageError("\"\(asked)\" could be \(names)")
        }
        return found.first?.app
    }
}
