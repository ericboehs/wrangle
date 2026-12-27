import Foundation

/// A single command of a closed app menu. Never traverse a submenu or guess by a shortcut.
public struct MenuChoice: Equatable, Sendable {
    public let menu, item: String

    public init?(menu: String, item: String) {
        guard [menu, item].allSatisfy({ name in
            !Self.key(name).isEmpty && name.rangeOfCharacter(from: .controlCharacters) == nil &&
                !name.contains(">") && name.range(of: #"(?i)\b(?:services|quit|log[ -]?out|sign[ -]?out|shut down|restart|terminal)\b"#,
                                                 options: .regularExpression) == nil
        }), !["apple", ""].contains(Self.key(menu)) else { return nil }
        self.menu = menu
        self.item = item
    }

    private static func key(_ name: String) -> String {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.hasSuffix("…") ? String(text.dropLast()) : text
    }

    public struct Entry: Equatable, Sendable {
        public let title: String
        public let enabled: Bool
        public init(_ title: String, enabled: Bool) { self.title = title; self.enabled = enabled }
    }

    /// Count disabled twins too. The first menu on macOS is always the Apple menu, in any language.
    public func index(in entries: [Entry], bar: Bool) -> Int? {
        let wanted = Self.key(bar ? menu : item)
        let matches = entries.indices.filter { Self.key(entries[$0].title) == wanted }
        guard matches.count == 1, let at = matches.first, entries[at].enabled, !bar || at != 0 else { return nil }
        return at
    }

    /// It is there and alone, but grey.
    public func isOff(in entries: [Entry]) -> Bool {
        let matches = entries.filter { Self.key($0.title) == Self.key(item) }
        return matches.count == 1 && !matches[0].enabled
    }

    /// Even a change only to the ellipsis between looks can mean another command.
    public func unchanged(_ before: [Entry], _ after: [Entry], bar: Bool) -> Bool {
        guard let index = index(in: before, bar: bar), self.index(in: after, bar: bar) == index else { return false }
        return before[index] == after[index]
    }
}
