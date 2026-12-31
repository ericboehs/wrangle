import Foundation

/// Positive evidence only. Missing or unfamiliar metadata leaves the ordinary deletion question intact.
public enum Recovery {
    public static func note(_ collection: String, cells: [String], lockAvailable: Bool, shared: Bool = false) -> Bool {
        guard lockAvailable, !shared, cells.count == 1,
              collection.range(of: #"\A.+ [–—-] [0-9]+ notes?\z"#, options: .regularExpression) != nil,
              collection.range(of: #"(?i)^(?:recently deleted|shared)\b"#, options: .regularExpression) == nil,
              cells[0].hasPrefix("ICMNoteListCell, Note[id="), cells[0].hasSuffix("]") else { return false }
        return UUID(uuidString: String(cells[0].dropFirst("ICMNoteListCell, Note[id=".count).dropLast())) != nil
    }

    public static func file(_ items: [URL], home: URL) -> Bool {
        guard items.count == 1, items[0].isFileURL, items[0].host?.isEmpty != false else { return false }
        let base = home.standardizedFileURL.pathComponents
        let path = items[0].standardizedFileURL.pathComponents
        guard path.starts(with: base), path.count > base.count else { return false }
        let relative = path.dropFirst(base.count)
        return relative.first != "Library" && !relative.contains { $0.hasPrefix(".") || $0.lowercased() == "trash" }
    }
}
