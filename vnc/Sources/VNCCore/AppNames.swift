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
/// letter case; every letter must still be there, so for a typed name a near miss never opens another app. Only what
/// was said to Wrangle Voice may go by its sound, with `bySound`, and only when no app has the name.
public enum AppNames {
    public static func opened(_ bundle: URL, running: URL?) -> Bool {
        guard let running else { return false }
        return running.resolvingSymlinksInPath().path == bundle.resolvingSymlinksInPath().path
    }

    public static func key(_ name: String) -> String {
        String(String.UnicodeScalarView(name.lowercased().unicodeScalars.filter {
            !$0.properties.isWhitespace && $0.properties.generalCategory != .dashPunctuation
        }))
    }

    /// Scan only on an exact lookup miss. Keep every alias from that scan for sound and policy checks.
    public static func lookup(_ name: String, exact: String?, installed: @autoclosure () -> [NamedApp],
                              identity: (NamedApp) -> String = { $0.path }) throws -> (path: String?, apps: [NamedApp]) {
        if let exact { return (exact, []) }
        let apps = installed()
        return (try match(name, in: apps, identity: identity)?.path, apps)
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

    public enum Heard: Equatable, Sendable {
        /// Exactly one app sounds like it, and no other comes near.
        case clear(NamedApp)
        /// Not sure: the apps that come nearest, best first. Empty when none does.
        case near([String])
    }

    /// A placement prefers an already open window. Never break a tie by
    /// dropping running candidates from the installed-app search.
    public static func forPlacement(_ heard: String, running: [NamedApp], installed: [NamedApp],
                                    identity: (NamedApp) -> String = { $0.path }) -> Heard {
        let active = bySound(heard, in: running, identity: identity)
        if case .clear = active { return active }
        if case .near(let names) = active, names.count > 1 { return active }
        return bySound(heard, in: running + installed, identity: identity)
    }

    /// For a name heard that no app has (`match` comes first): the app that sounds like it.
    public static func bySound(_ heard: String, in apps: [NamedApp], spokenOpen: Bool = false,
                               identity: (NamedApp) -> String = { $0.path }) -> Heard {
        // Common controls that sound like installed apps (Cancel / Console, Skip / Skype).
        guard !["cancel", "skip", "settings", "inbox"].contains(key(heard)), SoundMatch.harmless(heard) else { return .near([]) }
        var found: [(app: NamedApp, identity: String, score: Double)] = []
        for (name, score) in SoundMatch.ranked(heard, among: apps.map(\.name)) {
            // Two apps may have one name, and one app two.
            for app in apps where VNCSays.normalize(app.name) == VNCSays.normalize(name) {
                let id = identity(app)
                if !found.contains(where: { $0.identity == id }) { found.append((app, id, score)) }
            }
        }
        guard let best = found.first, best.score >= SoundMatch.clear,
            found.count == 1 || (found[1].score < SoundMatch.clear && best.score - found[1].score >= SoundMatch.ahead),
            SoundMatch.mayBeApp(heard, best.app.name) || (spokenOpen && closeShortName(heard, best.app.name)),
            SoundMatch.same(heard, best.app.name), SoundMatch.harmless(best.app.name)
        else { return .near(found.prefix(SoundMatch.mostLikely).map(\.app.name)) }
        return .clear(best.app)
    }

    /// In “open” alone, allow one close vowel in a three-letter name with four sounds (e.g. “dacks” for Dex).
    /// SoundMatch charges 0.3 for a close vowel; dropping a sound or changing a consonant costs more.
    private static func closeShortName(_ heard: String, _ name: String) -> Bool {
        guard name.count == 3, name.allSatisfy(\.isLetter), heard.allSatisfy(\.isLetter),
            !SoundMatch.otherApps.contains(heard.lowercased()) else { return false }
        return SoundMatch.readings(name).contains { target in
            target.count == 4 && SoundMatch.readings(heard).contains { said in
                said.count == 4 && said.first == target.first && SoundMatch.alike(said, target) >= 1 - 0.3 / 4
            }
        }
    }

    /// What is said when no app has the name. `near`: only for a name heard.
    public static func missing(_ name: String, near: [String] = []) -> String {
        let list = near.map { "\"\(FocusGuard.quoteLine($0))\"" }.joined(separator: ", ")
        return "there is no app named \"\(name)\"" + (near.isEmpty ? "" : "; near it: \(list)")
    }
}
